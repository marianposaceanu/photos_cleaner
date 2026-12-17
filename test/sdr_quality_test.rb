# frozen_string_literal: true

require_relative "test_helper"

class SdrQualityTest < Minitest::Test
  def measure(*scores, sample: true, frames: 23)
    PhotosCleaner::SdrQuality.new(frames, sample: sample).measure do |interval|
      { "frames" => 0.step(22, interval).map { |i| { "frameNum" => i } },
        "pooled_metrics" => { "vmaf" => { "mean" => scores.shift } } }
    end
  end

  def test_sample_only_outside_borderline_range
    [94.99, 97.01].each do |score|
      assert_equal({ "vmaf" => score, "vmaf_interval" => 5, "vmaf_frames" => 5 }, measure(score))
    end
  end

  def test_full_score_decides_inside_range
    [95, 96, 97].each do |sample|
      assert_equal({ "vmaf" => 95.9, "vmaf_interval" => 1, "vmaf_frames" => 23,
                     "sampled_vmaf" => sample }, measure(sample, 95.9))
    end
  end

  def test_full_by_default
    assert_equal 23, measure(98, sample: false).fetch("vmaf_frames")
  end

  def test_missing_last_sample
    assert_raises(PhotosCleaner::Error) { measure(99, frames: 26) }
  end
end
