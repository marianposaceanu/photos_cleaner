# frozen_string_literal: true

require_relative "test_helper"

class WorkflowTest < Minitest::Test
  SOURCE = "00000000-0000-0000-0000-000000000001"
  COPY = "00000000-0000-0000-0000-000000000002"

  # Stand in for the two macOS boundaries. The journal and media checks
  # still use real files, including across separate workflow invocations.
  class TestLibrary
    attr_reader :assets, :memberships, :timeline, :removed

    def initialize(folder)
      @folder = folder
      @assets = {}
      @memberships = {}
      @removed = []
      @timeline = [{ "id" => "previous", "taken" => 1 }]
      add_video(SOURCE, "source file")
      add_video(COPY, "copy")
      @timeline << { "id" => "next", "taken" => 3 }
    end

    def add_video(id, content)
      @assets[id] = {
        "id" => id, "filename" => "example.mov", "taken" => 2,
        "trash" => 0, "bytes" => content.bytesize
      }
      @folder.join(id).write(content)
      @memberships[id] = ["album"]
      @timeline << @assets.fetch(id)
    end

    def asset(id)
      @assets.fetch(id)
    end

    def file(asset)
      @folder.join(asset.fetch("id"))
    end

    def albums(asset)
      @memberships.fetch(asset.fetch("id"))
    end

    def details(_asset)
      { "ZFPS" => 60.0 }
    end

    def eligible!(_asset)
    end

    def check_item!(_asset)
    end

    def create_selection(_id)
      "selection"
    end

    def add(id, album)
      @memberships.fetch(id) << album
    end

    def trash(id, _album)
      @removed << id
      asset(id)["trash"] = 1
      @timeline.delete(asset(id))
    end

    def cleanup(album, _id)
      @memberships.fetch(SOURCE).delete(album)
    end
  end

  def setup
    @root = Pathname(Dir.mktmpdir)
    @library = TestLibrary.new(@root)
    @storage = @root.join("jobs")
    @journal = @storage.join(SOURCE, "job.json")
    @journal.dirname.mkpath
    original = @library.asset(SOURCE)
    job = {
      "source" => original,
      "phase" => "verified",
      "details" => @library.details(original),
      "albums" => ["album"],
      "replacement" => COPY,
      "report" => {
        "source_sha256" => PhotosCleaner.sha(@root.join(SOURCE)),
        "output_sha256" => PhotosCleaner.sha(@root.join(COPY)),
        "vmaf" => 98.6
      },
      "slot" => { "position" => 2, "total" => 3, "previous" => "previous", "next" => "next" }
    }
    @journal.write(JSON.generate(job))
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def run_step(action)
    workflow = PhotosCleaner::Workflow.new(SOURCE, library: @library, photos: @library, storage: @storage)
    workflow.run(action)
  end

  def test_only_the_original_moves_and_repeating_trash_cannot_remove_the_copy
    run_step("trash")

    assert_equal "complete", JSON.parse(@journal.read).fetch("phase")
    remaining = @library.timeline.map { |row| row.fetch("id") }
    assert_equal ["previous", COPY, "next"], remaining
    assert_equal ["album"], @library.memberships.fetch(SOURCE)
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_equal [SOURCE], @library.removed
  end

  def test_reimport_with_a_new_id_still_matches_a_previous_output
    @root.join(SOURCE).write("copy")
    previous = @storage.join(COPY)
    previous.mkpath
    @journal.rename(previous.join("job.json"))
    @library.timeline.delete(@library.asset(COPY))

    error = assert_raises(PhotosCleaner::Error) { run_step("prepare") }
    assert_equal "This file matches a previous encode", error.message
    refute @journal.exist?
  end

  class HDRWorkflow < PhotosCleaner::Workflow
    MIN_VMAF = 94.0
  end

  def test_hdr_threshold_does_not_change_default_workflow
    job = JSON.parse(@journal.read)
    job["report"]["vmaf"] = 94.0
    @journal.write(JSON.generate(job))
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed

    hdr = HDRWorkflow.new(SOURCE, library: @library, photos: @library, storage: @storage)
    assert_equal "verified", hdr.run("verify").fetch("phase")

    job["report"]["vmaf"] = 93.999
    @journal.write(JSON.generate(job))
    hdr = HDRWorkflow.new(SOURCE, library: @library, photos: @library, storage: @storage)
    assert_raises(PhotosCleaner::Error) { hdr.run("trash") }
    assert_empty @library.removed
  end

  def test_capture_time_change_stops_removal
    @library.asset(COPY)["taken"] = 4
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_fixed_offset_cannot_replace_a_named_time_zone
    job = JSON.parse(@journal.read)
    job["source"]["zone"] = "Europe/London"
    @journal.write(JSON.generate(job))
    @library.asset(SOURCE)["zone"] = "Europe/London"
    @library.asset(COPY)["zone"] = "GMT+0000"

    error = assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_equal "Photos metadata changed (zone)", error.message
    assert_empty @library.removed
  end

  def test_photos_rounding_with_matching_file_digests
    job = JSON.parse(@journal.read)
    job["details"]["ZFPS"] = 59.99987793
    @journal.write(JSON.generate(job))

    assert_equal "verified", run_step("verify").fetch("phase")
  end

  def test_changed_frame_rate_blocks_removal
    job = JSON.parse(@journal.read)
    job["details"]["ZFPS"] = 59.94
    @journal.write(JSON.generate(job))

    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_millisecond_precision_in_photos
    job = JSON.parse(@journal.read)
    job["source"]["duration"] = 22.202
    @journal.write(JSON.generate(job))
    @library.asset(SOURCE)["duration"] = 22.202
    @library.asset(COPY)["duration"] = 13_321 / 600.0
    assert_equal "verified", run_step("verify").fetch("phase")

    @library.asset(COPY)["duration"] = 22.203
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_photos_can_label_an_unlabelled_offset
    original = { "zone" => nil, "utc_offset" => 7200 }
    job = JSON.parse(@journal.read)
    job["source"].merge!(original)
    @journal.write(JSON.generate(job))
    @library.asset(SOURCE).merge!(original)
    @library.asset(COPY).merge!(original.merge("zone" => "GMT+0200"))
    assert_equal "verified", run_step("verify").fetch("phase")

    @library.asset(COPY)["zone"] = "GMT+0300"
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_a_missing_album_stops_removal
    @library.memberships.fetch(COPY).clear
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_a_different_neighbor_at_the_same_position_stops_removal
    @library.timeline.first["id"] = "different"
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_an_extra_item_at_the_same_capture_time_blocks_removal
    @library.timeline.first["taken"] = 2
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end

  def test_damaged_copy_cannot_replace_the_original
    @root.join(COPY).write("oops")
    assert_raises(PhotosCleaner::Error) { run_step("trash") }
    assert_empty @library.removed
  end
end
