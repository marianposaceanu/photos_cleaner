# frozen_string_literal: true

require "io/nonblock"

module PhotosCleaner
  # The HLG model expects two planar 10-bit 4K streams. Only the small JSON
  # result goes to disk. The decoder and scorer share blocking pipes.
  class HDRStream
    COLOR = %w[ref dist].flat_map do |side|
      ["--color_range_#{side}", "limited", "--color_primaries_#{side}", "bt2020",
       "--color_trc_#{side}", "hlg", "--color_matrix_#{side}", "bt2020nc"]
    end.freeze

    attr_reader :decoder

    def initialize(vmaf:, model:, ffmpeg: "ffmpeg")
      @vmaf = vmaf.to_s
      @model = model.to_s
      @ffmpeg = ffmpeg.to_s
    end

    def score(source, copy, frames)
      raise Error, "Empty reference" unless frames.positive?

      @decoder = :videotoolbox
      begin
        measure([source, copy], frames)
      rescue Error => e
        warn "VideoToolbox pipeline failed (#{e.message}). Retrying with software decoding."
        @decoder = :software
        measure([source, copy], frames)
      end
    end

    private

    def measure(inputs, frames)
      Dir.mktmpdir("hdr-score-") do |dir|
        report = File.join(dir, "score.json")
        stream(inputs, report)
        raise Error, "Missing VMAF report" unless File.file?(report)

        data = JSON.parse(File.read(report))
        raise Error, "Incomplete HDR score" if data.fetch("frames").size != frames

        data.fetch("pooled_metrics").fetch("vmaf").fetch("mean")
      end
    end

    def decode(file)
      args = [@ffmpeg, "-hide_banner", "-v", "error", "-xerror", "-nostdin", "-noautorotate"]
      args.push("-hwaccel", "videotoolbox") if decoder == :videotoolbox
      args + ["-i", file.to_s, "-map", "0:v:0", "-fps_mode", "passthrough",
              "-enc_time_base", "demux", "-pix_fmt", "yuv420p10le", "-f", "rawvideo", "pipe:1"]
    end

    def scorer(report)
      [@vmaf, "-r", "/dev/fd/3", "-d", "/dev/fd/4", "-w", "3840", "-h", "2160",
       "-p", "420", "-b", "10", *COLOR, "--model", "path=#{@model}", "--threads", "6",
       "--json", "--output", report]
    end

    def stream(inputs, report)
      children = []
      pipes = [IO.pipe, IO.pipe]
      begin
        pipes.flatten.each { |io| io.nonblock = false }
        children << Process.spawn(*scorer(report), 3 => pipes[0].first, 4 => pipes[1].first)
        inputs.each_with_index do |file, index|
          children << Process.spawn(*decode(file), out: pipes[index].last)
        end
      ensure
        pipes.flatten.each(&:close)
      end
      statuses = []
      statuses << Process.wait2(children.shift).last until children.empty?
      raise Error, "Decoder or scorer exited unsuccessfully" unless statuses.all?(&:success?)
    ensure
      children.each { |pid| Process.wait(pid) }
    end
  end
end
