# frozen_string_literal: true

module PhotosCleaner
  # Read-only comparison for single-layer Apple HEVC MOV files.
  class DolbyVision
    COLOR = %w[hevc hvc1 yuv420p10le tv bt2020 bt2020nc arib-std-b67].freeze
    FIELDS = %w[codec_name codec_tag_string pix_fmt color_range color_primaries color_space color_transfer].freeze
    TIMING = %w[width height time_base start_pts duration_ts nb_frames avg_frame_rate r_frame_rate].freeze
    PROFILE = %w[dv_profile dv_bl_signal_compatibility_id rpu_present_flag el_present_flag bl_present_flag].freeze

    def self.compare(source, candidate)
      original = new(source)
      copy = new(candidate)
      raise Error, "Dolby Vision signaling or timing changed" if original.properties != copy.properties

      metadata = original.rpus
      raise Error, "Dolby Vision metadata changed" if metadata != copy.rpus

      metadata.size
    end

    # Apple MOV samples use four-byte NAL lengths. HEVC type 62 carries the RPU.
    def self.rpu_digest(sample)
      offset = 0
      digest = nil
      while offset < sample.bytesize
        size = sample.unpack1("N", offset: offset)
        offset += 4
        raise Error, "Invalid HEVC unit" if size.nil? || size < 2 || offset + size > sample.bytesize

        type = (sample.getbyte(offset) >> 1) & 63
        if type == 62
          raise Error, "Multiple RPUs in one sample" if digest

          digest = Digest::SHA256.hexdigest(sample.byteslice(offset, size))
        end
        offset += size
      end
      digest || raise(Error, "Missing Dolby Vision RPU")
    end

    attr_reader :properties

    def initialize(path)
      @path = Pathname(path).realpath
      track = Encoder.video(Encoder.probe(@path))
      raise Error, "Expected 10-bit HLG HEVC" unless track.values_at(*FIELDS) == COLOR

      config = side_data(track, "DOVI configuration record")
      raise Error, "Expected Dolby Vision 8.4" unless config.values_at(*PROFILE) == [8, 4, 1, 0, 1]

      ambient = side_data(track, "Ambient viewing environment")
      @frames = Integer(track.fetch("nb_frames"))
      raise Error, "Empty video" unless @frames.positive?

      @properties = [config, ambient, TIMING.map { |key| track.fetch(key) }]
    end

    def rpus
      output = PhotosCleaner.run(
        "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
        "-show_entries", "packet=pts,pos,size", "-of", "json", @path
      )
      packets = JSON.parse(output).fetch("packets")
      raise Error, "Incomplete video" if packets.size != @frames

      @path.open("rb") do |io|
        packets.each_with_object({}) do |packet, result|
          pts = packet.fetch("pts")
          raise Error, "Duplicate timestamp" if result.key?(pts)

          size = Integer(packet.fetch("size"))
          sample = io.pread(size, Integer(packet.fetch("pos")))
          raise Error, "Truncated sample" if sample.bytesize != size

          result[pts] = self.class.rpu_digest(sample)
        end
      end
    end

    private

    def side_data(track, type)
      matches = Array(track["side_data_list"]).select { |entry| entry["side_data_type"] == type }
      raise Error, "Expected one #{type}" unless matches.one?

      matches.first
    end
  end
end
