# frozen_string_literal: true

require_relative "test_helper"

class EncoderTest < Minitest::Test
  def test_only_explicit_sdr_can_pass
    track = {
      "codec_name" => "h264",
      "pix_fmt" => "yuv420p",
      "color_transfer" => "bt709",
      "color_space" => "bt709",
      "color_primaries" => "bt709"
    }
    assert PhotosCleaner::Encoder.sdr?(track)
    [nil, "arib-std-b67", "smpte2084"].each do |transfer|
      refute PhotosCleaner::Encoder.sdr?(track.merge("color_transfer" => transfer))
    end
    refute PhotosCleaner::Encoder.sdr?(track.merge("pix_fmt" => "yuv420p10le"))
    dolby_vision = [{ "side_data_type" => "DOVI configuration record" }]
    refute PhotosCleaner::Encoder.sdr?(track.merge("side_data_list" => dolby_vision))
  end

  def test_malformed_child_cannot_escape_parent
    box = PhotosCleaner::Movie::Box.new("moov", [999, "trak"].pack("Na4"))
    assert_raises(PhotosCleaner::Error) { box.children }
  end

  def test_unknown_quality_setting_fails_before_reading_input
    error = assert_raises(PhotosCleaner::Error) { PhotosCleaner::Encoder.new("unused.mov", crf: 30) }
    assert_includes error.message, "Expected CRF 18 or 20"
  end

  def test_probe_flags_a_tiny_bitrate_without_writing_a_review_movie
    Dir.mktmpdir do |dir|
      source = File.join(dir, "solid.mov")
      color = "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv"
      PhotosCleaner.run(
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=s=3840x2160:r=60:d=1,#{color}",
        "-c:v", "libx265", "-preset", "ultrafast", "-x265-params", PhotosCleaner::Encoder::X265_SETTINGS,
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", source
      )

      report = PhotosCleaner::Encoder.new(source).estimate_size
      assert_equal "low", report.fetch("priority")
      assert_operator report.fetch("estimated_video_size_ratio"), :>=, 1.5
      assert_equal ["solid.mov"], Dir.children(dir)
    end
  end

  def test_real_encoding_and_metadata
    Dir.mktmpdir do |dir|
      source = File.join(dir, "source clip.mov")
      output = File.join(dir, "result.mov")
      color = "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv"
      PhotosCleaner.run(
        "ffmpeg", "-v", "error",
        "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30,#{color}",
        "-f", "lavfi", "-i", "sine=frequency=440", "-t", "1.5", "-c:v", "libx264",
        "-pix_fmt", "yuv420p", "-crf", "8", "-bf", "0", "-color_range", "tv",
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
        "-video_track_timescale", "600", "-movie_timescale", "600", "-c:a", "aac",
        "-metadata", "creation_time=2020-06-02T10:00:00Z",
        "-metadata", "com.apple.quicktime.location.ISO6709=+01.0000+002.0000/",
        "-movflags", "use_metadata_tags", source
      )
      encoder = PhotosCleaner::Encoder.new(source)
      assert_equal "unknown", encoder.estimate_size.fetch("priority")
      refute encoder.x265_source?
      unchanged = assert_raises(PhotosCleaner::Error) { encoder.verify(source) }
      assert_includes unchanged.message, "Original #{File.size(source)} bytes, encoded copy #{File.size(source)} bytes."

      report = encoder.encode(output)
      assert_equal 20, report.fetch("crf")
      assert_equal 45, report.fetch("frames")
      assert_operator report.fetch("vmaf"), :>=, 96
      assert_operator File.size(output), :<, File.size(source)
      assert PhotosCleaner::Encoder.new(output).x265_source?
      info = PhotosCleaner::Encoder.probe(output)
      assert_equal "hevc", PhotosCleaner::Encoder.video(info).fetch("codec_name")
      assert_equal "+01.0000+002.0000/", info.dig("format", "tags", "com.apple.quicktime.location.ISO6709")
      assert_raises(PhotosCleaner::Error) { encoder.encode(output) }

      alternate = File.join(dir, "alternate.mov")
      alternate_report = PhotosCleaner::Encoder.new(source, crf: 18).encode(alternate)
      assert_equal 18, alternate_report.fetch("crf")
      assert_operator alternate_report.fetch("vmaf"), :>=, 96
      assert_operator File.size(alternate), :>, File.size(output)
    end
  end
end
