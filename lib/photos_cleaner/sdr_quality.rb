# frozen_string_literal: true

module PhotosCleaner
  # The caller runs libvmaf and returns the JSON report for each requested interval.
  class SdrQuality
    INTERVAL = 5
    BORDERLINE = (95.0..97.0)

    def initialize(frames, sample: false)
      raise Error, "Missing frame count" unless frames.positive?

      @frames = frames
      @sample = sample
    end

    def measure(&compare)
      if @sample && @frames >= INTERVAL
        sample = score(INTERVAL, &compare)
        return sample unless BORDERLINE.cover?(sample.fetch("vmaf"))

        return score(1, &compare).merge("sampled_vmaf" => sample.fetch("vmaf"))
      end

      score(1, &compare)
    end

    private

    def score(interval)
      report = yield interval
      numbers = report.fetch("frames").map { |frame| frame.fetch("frameNum") }
      expected = 0.step(@frames - 1, interval).to_a
      raise Error, "Incomplete VMAF comparison" unless numbers == expected

      mean = report.fetch("pooled_metrics").fetch("vmaf").fetch("mean")
      raise Error, "Invalid VMAF" unless mean.is_a?(Numeric) && mean.between?(0, 100)

      { "vmaf" => mean, "vmaf_interval" => interval, "vmaf_frames" => numbers.size }
    end
  end
end
