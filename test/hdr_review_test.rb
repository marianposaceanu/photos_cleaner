# frozen_string_literal: true

require_relative "test_helper"
require_relative "../lib/photos_cleaner/hdr_review"

class HDRReviewTest < Minitest::Test
  def movie(path, transfer: "arib-std-b67", model: "camera", location: "+01.00+002.00/")
    color = "setparams=color_primaries=bt2020:color_trc=#{transfer}:colorspace=bt2020nc:range=tv"
    PhotosCleaner.run(
      "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=s=64x64:r=1:d=1,format=yuv420p10le,#{color}",
      "-c:v", "libx265", "-x265-params", "pools=1:log-level=error",
      "-pix_fmt", "yuv420p10le", "-color_range", "tv", "-color_trc", transfer,
      "-colorspace", "bt2020nc", "-color_primaries", "bt2020", "-movflags", "use_metadata_tags",
      "-metadata", "com.apple.quicktime.model=#{model}",
      "-metadata", "com.apple.quicktime.location.ISO6709=#{location}", path
    )
    path
  end

  def test_size_and_quality_boundaries
    Dir.mktmpdir do |dir|
      source = movie(Pathname(dir).join("source.mov"))
      copy = Pathname(dir).join("copy.mov")
      copy.write(source.binread)
      assert_raises(PhotosCleaner::Error) { PhotosCleaner::HDRReview.new(source).verify(copy) { flunk } }
      source.open("ab") { |file| file.write([64, "free", ""].pack("Na4a56")) }
      review = PhotosCleaner::HDRReview.new(source)
      report = review.verify(copy) do |original, output, frames|
        assert_equal [source, copy, 1], [original, output, frames]
        94.0
      end
      assert_equal 94.0, report.fetch("vmaf")
      assert_raises(PhotosCleaner::Error) { review.verify(copy) { 93.999 } }
    end
  end

  def test_hdr_and_metadata_are_checked_before_scoring
    Dir.mktmpdir do |dir|
      source = movie(Pathname(dir).join("source.mov"))
      source.open("ab") { |file| file.write([64, "free", ""].pack("Na4a56")) }
      review = PhotosCleaner::HDRReview.new(source)
      [{ transfer: "bt709" }, { model: "other" }, { location: "+02.00+003.00/" }].each_with_index do |tags, i|
        copy = movie(Pathname(dir).join("copy#{i}.mov"), **tags)
        error = assert_raises(PhotosCleaner::Error) { review.verify(copy) { flunk } }
        assert_match(/HLG|GPS/, error.message)
      end
    end
  end
end
