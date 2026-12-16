# frozen_string_literal: true

module PhotosCleaner
  class Encoder
    DEFAULT_CRF = 20
    MIN_VMAF = 96.0
    HDR_METADATA = /dovi|dolby|hdr|mastering|light\slevel/i
    X265_SETTINGS = "log-level=error:pools=6:frame-threads=2"
    VIDEO_PROPERTIES = %w[width height pix_fmt color_range color_space color_transfer
                          color_primaries avg_frame_rate r_frame_rate side_data_list].freeze
    TIMING = %w[codec_type time_base start_pts duration_ts nb_frames].freeze

    def self.probe(path)
      output = PhotosCleaner.run("ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", path)
      JSON.parse(output)
    end

    def self.video(info)
      tracks = info.fetch("streams").select { |s| s.fetch("codec_type") == "video" }
      raise Error, "Expected exactly one video stream" unless tracks.one?

      tracks.first
    end

    def self.sdr?(track)
      return false unless %w[hevc h264].include?(track["codec_name"])
      return false if track["pix_fmt"] != "yuv420p"
      return false if %w[color_primaries color_transfer color_space].any? { |key| track[key] != "bt709" }

      Array(track["side_data_list"]).none? { |entry| HDR_METADATA.match?(entry["side_data_type"]) }
    end

    def initialize(source, crf: DEFAULT_CRF)
      raise Error, "Expected CRF 18 or 20" unless [18, 20].include?(crf)

      @crf = crf
      @source = Pathname(source).realpath
      @original = self.class.probe(@source)
      @track = self.class.video(@original)
      raise Error, "Expected an 8-bit BT.709 SDR clip" unless self.class.sdr?(@track)
    end

    def x265_source?
      @track.dig("tags", "encoder").to_s.downcase.include?("x265")
    end

    def estimate_size
      SizeProbe.new(@source, @track).estimate
    end

    def encode(output)
      output = Pathname(output).expand_path
      raise Error, "Destination exists" if output.exist? || output.symlink?

      movie = Movie.new(@source)
      Dir.mktmpdir("encode-", output.dirname) do |dir|
        video = File.join(dir, "video.mov")
        candidate = File.join(dir, "candidate.mov")
        ffmpeg(
          "-noautorotate", "-i", @source,
          "-map", "0:v:0", "-map_metadata", "-1", "-an",
          *video_options,
          "-fps_mode", "passthrough", "-enc_time_base", "demux",
          "-movie_timescale", movie.timescale, "-video_track_timescale", video_timescale,
          "-tag:v", "hvc1", video
        )
        movie.write_with_video(Movie.new(video), candidate)
        report = verify(candidate).merge(encoder_settings)
        File.utime(@source.atime, @source.mtime, candidate)
        File.link(candidate, output)
        report
      end
    end

    def verify(output)
      output = Pathname(output).realpath
      if output.size >= @source.size
        raise Error, "No space saving. Original #{@source.size} bytes, encoded copy #{output.size} bytes."
      end

      info = self.class.probe(output)
      check_streams(info, output)
      source_pts = timestamps(@source)
      raise Error, "Incomplete frame count" if source_pts.size != Integer(@track.fetch("nb_frames"))
      raise Error, "Frame timestamps changed" if source_pts != timestamps(output)

      ffmpeg("-xerror", "-noautorotate", "-i", output, "-map", "0:v:0", "-map", "0:a?", "-f", "null", "-")
      score = vmaf(output, source_pts.size)
      raise Error, "VMAF #{score} below #{self.class::MIN_VMAF}" unless score.between?(self.class::MIN_VMAF, 100.0)

      {
        "original_bytes" => @source.size,
        "output_bytes" => output.size,
        "frames" => source_pts.size,
        "vmaf" => score,
        "source_sha256" => PhotosCleaner.sha(@source),
        "output_sha256" => PhotosCleaner.sha(output)
      }
    end

    private

    def video_options
      ["-c:v", "libx265", "-preset", "medium", "-crf", @crf.to_s, "-x265-params", X265_SETTINGS]
    end

    def encoder_settings
      { "crf" => @crf }
    end

    def ffmpeg(*args, **options)
      PhotosCleaner.run("ffmpeg", "-v", "error", "-nostdin", "-n", *args, **options)
    end

    def video_timescale
      numerator, denominator = @track.fetch("time_base").split("/").map(&:to_i)
      raise Error, "Unsupported video time base" if numerator != 1
      raise Error, "Invalid time base denominator" unless denominator.positive?

      denominator
    end

    def timestamps(path)
      values = PhotosCleaner.run("ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
                                 "-show_entries", "packet=pts", "-of", "json", path)
      JSON.parse(values).fetch("packets").map { |packet| packet.fetch("pts") }.sort
    end

    def stream_hash(path, index)
      ffmpeg("-noautorotate", "-i", path, "-map", "0:#{index}", "-c", "copy", "-f", "hash", "-hash", "sha256", "-")
    end

    def check_streams(info, output)
      raise Error, "File tags changed" unless @original.dig("format", "tags") == info.dig("format", "tags")
      raise Error, "Stream count changed" unless @original.fetch("streams").size == info.fetch("streams").size

      @original.fetch("streams").zip(info.fetch("streams")).each_with_index do |(before, after), index|
        keys = TIMING
        if before["codec_type"] == "video"
          keys += VIDEO_PROPERTIES
          raise Error, "Expected HEVC" unless after["codec_tag_string"] == "hvc1"
          if before.dig("tags", "creation_time") != after.dig("tags", "creation_time")
            raise Error, "Track creation date changed"
          end
        else
          keys += %w[codec_tag_string tags extradata_size]
          expected_digest = stream_hash(@source, index)
          raise Error, "Track #{index} changed" if stream_hash(output, index) != expected_digest
        end
        differences = keys.reject { |key| before[key] == after[key] }
        raise Error, "Track #{index} changed #{differences.join(', ')}" unless differences.empty?
      end
    end

    def vmaf(output, frames)
      Dir.mktmpdir("quality-") do |dir|
        filter = "[0:v:0]settb=AVTB,setpts=PTS-STARTPTS[x];[1:v:0]settb=AVTB,setpts=PTS-STARTPTS[y];" \
                 "[x][y]libvmaf=n_threads=6:log_fmt=json:log_path=score.json"
        ffmpeg("-noautorotate", "-i", output, "-noautorotate", "-i", @source,
               "-filter_complex", filter, "-an", "-f", "null", "-", chdir: dir)
        metrics = File.read(File.join(dir, "score.json"))
        report = JSON.parse(metrics)
        raise Error, "Incomplete VMAF comparison" unless report.fetch("frames").size == frames

        report.fetch("pooled_metrics").fetch("vmaf").fetch("mean")
      end
    end
  end
end
