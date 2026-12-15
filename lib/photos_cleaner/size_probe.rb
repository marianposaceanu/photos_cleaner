# frozen_string_literal: true

module PhotosCleaner
  # Estimate only the video stream. The audio and metadata will be copied.
  class SizeProbe
    LOW_PRIORITY_RATIO = 1.5
    SAMPLE_PIXELS = 3 * 512 * 512
    FRAMES = 60
    FILTER = [
      "[0:v:0]split=3[a][b][c]",
      "[a]crop=512:512:iw/4-256:ih/4-256[x]",
      "[b]crop=512:512[i]",
      "[c]crop=512:512:3*iw/4-256:3*ih/4-256[y]",
      "[x][i][y]hstack=inputs=3[out]"
    ].join(";").freeze

    def initialize(source, track)
      @source = source
      @track = track
    end

    def estimate
      return unknown unless supported?

      sizes = packet_sizes
      return unknown if sizes.size != FRAMES

      pixels = @track.fetch("width") * @track.fetch("height")
      estimated_rate = sizes.sum * 8.0 * pixels / SAMPLE_PIXELS
      ratio = estimated_rate / @track.fetch("bit_rate").to_i
      {
        "priority" => ratio >= LOW_PRIORITY_RATIO ? "low" : "normal",
        "sample_crf" => 20,
        "estimated_video_size_ratio" => ratio.round(3)
      }
    end

    private

    def unknown
      { "priority" => "unknown", "reason" => "Need one full second of 4K HEVC at 60 fps with a known bitrate" }
    end

    def supported?
      return false if @track["codec_name"] != "hevc"
      return false if @track.values_at("width", "height").sort != [2160, 3840]
      return false if @track["avg_frame_rate"] != "60/1"
      return false if @track["r_frame_rate"] != "60/1"
      return false if @track["duration"].to_f < 1

      @track["bit_rate"].to_i.positive?
    end

    def packet_sizes
      offset = (@track.fetch("duration").to_f - 1) / 2
      output = PhotosCleaner.run(
        "ffmpeg", "-v", "error", "-nostdin", "-xerror", "-ss", offset,
        "-noautorotate", "-i", @source, "-filter_complex", FILTER,
        "-map", "[out]", "-frames:v", FRAMES, "-an", "-fps_mode", "passthrough",
        "-c:v", "libx265", "-preset", "medium", "-crf", "20",
        "-x265-params", Encoder::X265_SETTINGS, "-f", "framecrc", "-"
      )
      # FFmpeg's framecrc muxer writes one row per packet with its size in column five.
      output.each_line.filter_map do |line|
        next if line.start_with?("#")

        Integer(line.split(",").fetch(4))
      end
    end
  end
end
