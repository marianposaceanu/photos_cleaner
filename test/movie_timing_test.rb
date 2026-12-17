# frozen_string_literal: true

require_relative "test_helper"

class MovieTimingTest < Minitest::Test
  Box = PhotosCleaner::Movie::Box

  def track(duration, delay, media: 1000)
    header = Box.new("mdhd", [0, 0, 0, 600, media].pack("N*"))
    edit = Box.new("elst", [0, 1, duration, delay, 65_536].pack("N*"))
    Box.new("trak", Box.new("mdia", header.bytes).bytes + Box.new("edts", edit.bytes).bytes)
  end

  def adjust(original, encoded)
    movie = PhotosCleaner::Movie.allocate
    movie.define_singleton_method(:timescale) { 600 }
    movie.send(:adjust_delay, original, encoded)
  end

  def test_preserves_camera_endpoint_and_uses_encoder_delay
    result = adjust(track(999, 0), track(1000, 20))
    assert_equal [0, 1, 999, 20, 65_536], result.child("edts", "elst").data.unpack("N*")
  end

  def test_rejects_larger_or_unexplained_duration_changes
    assert_raises(PhotosCleaner::Error) { adjust(track(998, 0), track(1000, 20)) }
    assert_raises(PhotosCleaner::Error) { adjust(track(998, 0), track(999, 20)) }
    assert_raises(PhotosCleaner::Error) { adjust(track(999, 0), track(1000, 20, media: 1001)) }
  end
end
