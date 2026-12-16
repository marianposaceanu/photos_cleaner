# frozen_string_literal: true

require_relative "test_helper"

class TimelineTest < Minitest::Test
  def setup
    @baseline = %w[first original next]
    @job = { "phase" => "complete", "source" => { "id" => "original" }, "replacement" => "copy" }
  end

  def check(ids, pending_copy: nil)
    rows = ids.map { |id| { "id" => id } }
    PhotosCleaner::Timeline.check_order!(@baseline, rows, [@job], pending_copy:)
  end

  def test_completed_replacement_after_original_is_purged
    assert check(%w[first copy next])
    assert check(%w[first copy next pending], pending_copy: "pending")
  end

  def test_other_changes_still_stop_replacement
    assert_raises(PhotosCleaner::Error) { check(%w[first next copy]) }
    assert_raises(PhotosCleaner::Error) { check(%w[first copy next], pending_copy: "absent") }
    assert_raises(PhotosCleaner::Error) { check(%w[first copy next extra]) }
    @job["phase"] = "imported"
    assert_raises(PhotosCleaner::Error) { check(%w[first copy next]) }
  end
end
