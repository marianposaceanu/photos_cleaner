# frozen_string_literal: true

require_relative "test_helper"
require_relative "../lib/photos_cleaner/dolby_vision"

class DolbyVisionTest < Minitest::Test
  def unit(type, payload)
    data = [type << 1, 1].pack("CC") + payload
    [data.bytesize].pack("N") + data
  end

  def digest(bytes)
    PhotosCleaner::DolbyVision.rpu_digest(bytes)
  end

  def test_only_the_dolby_vision_unit_is_hashed
    original = unit(1, "picture") + unit(62, "metadata")
    assert_equal digest(original), digest(unit(1, "changed") + unit(62, "metadata"))
    refute_equal digest(original), digest(unit(1, "picture") + unit(62, "changed"))
  end

  def test_missing_or_duplicate_rpu_fails
    assert_raises(PhotosCleaner::Error) { digest(unit(1, "picture")) }
    assert_raises(PhotosCleaner::Error) { digest(unit(62, "metadata") * 2) }
  end

  def test_truncated_sample_fails
    assert_raises(PhotosCleaner::Error) { digest(unit(62, "metadata").chop) }
    assert_raises(PhotosCleaner::Error) { digest(unit(62, "metadata") + "x") }
  end
end
