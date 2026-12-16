# frozen_string_literal: true

module PhotosCleaner
  class Workflow
    MIN_VMAF = Encoder::MIN_VMAF
    STORAGE = Pathname(Dir.home).join("Library/Application Support/photos_cleaner")
    INTERNAL = %w[pk id disk directory bytes].freeze
    PREPARED = "prepared"
    VERIFIED = "verified"
    COMPLETE = "complete"
    FPS_TOLERANCE = 0.0002

    def initialize(id, library: Library.new, photos: Photos.new, storage: STORAGE, crf: Encoder::DEFAULT_CRF)
      raise Error, "Specify a single video UUID" unless Library::UUID.match?(id)

      @id = id
      @crf = crf
      @library = library
      @photos = photos
      @storage = Pathname(storage)
      @directory = @storage.join(id)
      @journal = @directory.join("job.json")
    end

    def probe
      original = @library.asset(@id)
      @library.eligible!(original)
      @photos.check_item!(original)
      source_encoder(original).estimate_size
    end

    def run(action)
      @directory.mkpath
      @directory.join("lock").open("a") do |lock|
        locked = lock.flock(File::LOCK_EX | File::LOCK_NB)
        raise Error, "Another job is running for this video" unless locked

        @job = @journal.file? ? JSON.parse(@journal.read) : {}
        if @job.any? && @job.dig("source", "id") != @id
          raise Error, "This job belongs to another original"
        end

        case action
        when "prepare" then prepare
        when "import" then import
        when "verify" then verify
        when "trash" then trash
        else raise Error, "Unknown action"
        end
        summary = @job.slice("phase", "report", "replacement", "slot")
        summary.merge("review" => output.to_s)
      end
    end

    private

    def save(phase)
      @job["phase"] = phase
      temp = @journal.sub_ext(".new")
      temp.write(JSON.pretty_generate(@job))
      temp.rename(@journal)
    end

    def output
      name = @job.fetch("source").fetch("filename")
      raise Error, "Invalid filename" unless Library::MOV_NAME.match?(name)

      @directory.join(name)
    end

    def check_history!(source)
      digest = nil
      @storage.glob("*/job.json").each do |path|
        job = JSON.parse(path.read)
        raise Error, "This video is already a replacement" if job["replacement"] == @id

        previous = job.dig("report", "output_sha256")
        next unless previous

        digest ||= PhotosCleaner.sha(source)
        raise Error, "This file matches a previous encode" if previous == digest
      end
    end

    def prepare
      raise Error, "A job already exists for this UUID" unless @job.empty?

      original = @library.asset(@id)
      @library.eligible!(original)
      @photos.check_item!(original)
      @job = {
        "source" => original,
        "albums" => @library.albums(original),
        "details" => @library.details(original),
        "slot" => Timeline.slot(@library.timeline, @id)
      }
      @job["report"] = source_encoder(original).encode(output)
      save(PREPARED)
    end

    def source_encoder(original)
      source = @library.file(original)
      check_history!(source)
      encoder = Encoder.new(source, crf: @crf)
      raise Error, "This video was already encoded with x265" if encoder.x265_source?

      encoder
    end

    def check_original!
      source = @library.asset(@id)
      raise Error, "Original changed" unless source == @job.fetch("source")

      @library.eligible!(source)
      @photos.check_item!(source)
      check_file(source, "source_sha256")
      expected = @job.fetch("albums").dup
      expected << @job["selection"] if @job["selection"]
      raise Error, "Original albums changed" unless @library.albums(source) == expected.sort

      expected_slot!(@id, excluding: @job["replacement"])
    end

    def import
      raise Error, "Prepare a clip before importing it" if @job["phase"] != PREPARED

      check_original!
      review_hash = PhotosCleaner.sha(output)
      raise Error, "Review file changed" if review_hash != @job.dig("report", "output_sha256")

      save("importing")
      replacement = @photos.import(output)
      raise Error, "Did not import a distinct item" if replacement == @id || !Library::UUID.match?(replacement)

      @job["replacement"] = replacement
      save("imported")
      @job.fetch("albums").each { |album| @photos.add(replacement, album) }
      verify
    end

    def check_file(asset, key)
      digest = PhotosCleaner.sha(@library.file(asset))
      raise Error, "Checksum mismatch" if digest != @job.fetch("report").fetch(key)
    end

    def expected_slot!(id, excluding: nil)
      observed = Timeline.slot(@library.timeline, id, excluding: excluding)
      raise Error, "Library position or neighbors changed" unless observed == @job.fetch("slot")
    end

    def check_metadata!(copy)
      expected = @job.fetch("source").except(*INTERNAL)
      actual = copy.except(*INTERNAL)
      # Some Photos imports store the original duration rounded to milliseconds.
      # The encoder independently requires exact track durations and frame timestamps.
      if expected["duration"].is_a?(Numeric) && actual["duration"].is_a?(Numeric)
        expected["duration"] = expected["duration"].round(3)
        actual["duration"] = actual["duration"].round(3)
      end
      if expected.key?("zone") && expected["zone"].nil? && expected["utc_offset"].is_a?(Integer)
        offset = expected["utc_offset"]
        fixed_zone = format("GMT%s%02d%02d", offset.negative? ? "-" : "+", offset.abs / 3600, offset.abs / 60 % 60)
        actual["zone"] = nil if actual["zone"] == fixed_zone
      end
      fields = expected.keys | actual.keys
      changed = fields.reject { |key| expected.slice(key) == actual.slice(key) }
      raise Error, "Photos metadata changed (#{changed.join(', ')})" if changed.any?

      before = @job.fetch("details")
      after = @library.details(copy)
      raise Error, "Extended metadata changed" if before.except("ZFPS") != after.except("ZFPS")

      if before["ZFPS"] != after["ZFPS"]
        raise Error, "Missing frame rate" if before["ZFPS"].nil? || after["ZFPS"].nil?

        difference = (before.fetch("ZFPS") - after.fetch("ZFPS")).abs
        raise Error, "Frame rate changed" if difference >= FPS_TOLERANCE
      end
      raise Error, "Album membership changed" unless @library.albums(copy) == @job.fetch("albums")

      @photos.check_item!(copy)
    end

    def verify
      replacement = @job["replacement"]
      raise Error, "No imported replacement" if replacement.nil? || replacement == @id

      removed = @library.asset(@id).fetch("trash") == 1
      check_original! unless removed
      copy = @library.asset(replacement)
      check_metadata!(copy)
      check_file(copy, "output_sha256")
      report = @job.fetch("report")
      raise Error, "No space saving" if copy.fetch("bytes") >= @job.fetch("source").fetch("bytes")
      raise Error, "Quality check failed" if report.fetch("vmaf") < self.class::MIN_VMAF

      expected_slot!(replacement, excluding: removed ? nil : @id)
      save(removed ? COMPLETE : VERIFIED)
      if removed && @job["selection"]
        @photos.cleanup(@job.fetch("selection"), replacement)
        @job.delete("selection")
        save(COMPLETE)
      end
    end

    def select_original
      @job["selection"] = @photos.create_selection(@id)
      save("selecting")
      @photos.add(@id, @job.fetch("selection"))
    end

    def trash
      raise Error, "Run import and verify first" if @job["phase"] != VERIFIED

      verify
      return if @job["phase"] == COMPLETE

      select_original if @job["selection"].nil?
      verify
      return if @job["phase"] == COMPLETE

      save("trash requested")
      @photos.trash(@id, @job.fetch("selection"))
      60.times do
        return verify if @library.asset(@id).fetch("trash") == 1

        sleep 0.5
      end
      raise Error, "Original still active. Check Photos and run verify again."
    end
  end
end
