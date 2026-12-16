# frozen_string_literal: true

module PhotosCleaner
  # The caller supplies a full-clip HDR scorer for the HLG base picture.
  class HDRReview
    MIN_VMAF = 94.0
    COLOR_FIELDS = %w[pix_fmt color_transfer color_primaries color_space color_range].freeze
    HLG = %w[yuv420p10le arib-std-b67 bt2020 bt2020nc tv].freeze

    def initialize(source)
      @source = source
      @original = Encoder.probe(source)
    end

    def verify(output)
      if output.size >= @source.size
        raise Error, "No space saving. Original #{@source.size} bytes, encoded copy #{output.size} bytes."
      end

      copy = Encoder.probe(output)
      [@original, copy].each do |info|
        video = Encoder.video(info)
        raise Error, "Expected 10-bit HLG BT.2020" if video.values_at(*COLOR_FIELDS) != HLG
      end
      raise Error, "GPS or camera tags changed" if metadata(@original) != metadata(copy)

      frames = Integer(Encoder.video(@original).fetch("nb_frames"))
      raise Error, "Empty reference" unless frames.positive?

      score = yield(@source, output, frames)
      raise Error, "VMAF #{score} below #{MIN_VMAF}" if score < MIN_VMAF
      raise Error, "Invalid HDR score" unless score.between?(MIN_VMAF, 100.0)

      {
        "original_bytes" => @source.size, "output_bytes" => output.size,
        "frames" => frames, "vmaf" => score, "review" => "HLG and camera metadata",
        "source_sha256" => PhotosCleaner.sha(@source),
        "output_sha256" => PhotosCleaner.sha(output)
      }
    end

    private

    def metadata(info)
      tags = info.fetch("format").fetch("tags")
      tags.select do |key, _|
        key.start_with?("com.apple.quicktime.") || %w[creation_time location location-eng make model].include?(key)
      end
    end
  end
end
