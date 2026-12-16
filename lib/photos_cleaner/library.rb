# frozen_string_literal: true

require "sqlite3"

module PhotosCleaner
  # Photos owns this Core Data schema. Keep the SQLite-specific queries here,
  # bind values and let a missing column stop the operation.
  class Library
    UUID = /
      \A[0-9A-F]{8}        # Start with eight hexadecimal digits.
      (?:-[0-9A-F]{4}){3}  # Three groups of four digits.
      -[0-9A-F]{12}\z      # Final twelve digits, no Photos URL suffix.
    /x
    MOV_NAME = /
      \A[^\x00-\x1f\/]+  # One filename, excluding controls and path separators.
      \.mov\z            # Require the QuickTime extension at the end.
    /ix
    INACTIVE_FLAGS = %w[trash hidden visibility favorite edits subtype].freeze
    ANNOTATIONS = %w[title caption alt].freeze
    VISIBLE = "a.ztrashedstate = 0 AND a.zhidden = 0 AND a.zvisibilitystate = 0"
    VIDEO = <<~SQL.freeze
      SELECT a.zuuid AS id, a.z_pk AS pk, a.zdatecreated AS taken, a.zduration AS duration,
             a.zwidth AS width, a.zheight AS height, a.zorientation AS orientation,
             a.zlatitude AS latitude, a.zlongitude AS longitude, a.zkindsubtype AS subtype,
             a.zfavorite AS favorite, a.zadjustmentsstate AS edits, a.ztrashedstate AS trash,
             a.zhidden AS hidden, a.zvisibilitystate AS visibility, a.zplaybackstyle AS playback,
             a.zplaybackvariation AS variation, a.zdirectory AS directory, a.zfilename AS disk,
             b.zoriginalfilename AS filename, b.zoriginalfilesize AS bytes, b.ztitle AS title,
             b.zassetdescription AS caption, b.zaccessibilitydescription AS alt,
             b.ztimezoneoffset AS utc_offset, b.ztimezonename AS zone, b.zexiftimestampstring AS exif_date
        FROM zasset a JOIN zadditionalassetattributes b ON b.z_pk = a.zadditionalattributes
       WHERE a.zkind = 1
    SQL

    def initialize
      @root = Pathname(Dir.home).join("Pictures", "Photos Library.photoslibrary")
      @database = @root.join("database", "Photos.sqlite")
    end

    def videos
      query("#{VIDEO} AND #{VISIBLE} ORDER BY b.zoriginalfilesize DESC")
    end

    def asset(id)
      raise Error, "Expected a Photos UUID" unless UUID.match?(id)

      found = query("#{VIDEO} AND a.zuuid = ?", id)
      found.first || raise(Error, "Video missing from this library")
    end

    def file(asset)
      root = @root.join("originals").realpath
      path = root.join(asset.fetch("directory"), asset.fetch("disk")).realpath
      raise Error, "Unexpected path" unless path.to_s.start_with?("#{root}/")
      raise Error, "Missing original" unless path.file?
      raise Error, "Incomplete original" unless path.size == asset.fetch("bytes")

      path
    end

    def albums(asset)
      albums = query(<<~SQL, asset.fetch("pk"))
        SELECT g.zuuid AS id FROM zgenericalbum g JOIN z_34assets b ON b.z_34albums = g.z_pk
        WHERE g.ztrashedstate = 0 AND g.zkind = 2 AND b.z_3assets = ?
      SQL
      albums.map { |album| album.fetch("id") }.sort
    end

    def details(asset)
      row = query("SELECT * FROM zextendedattributes WHERE zasset = ?", asset.fetch("pk")).first
      raise Error, "Extended metadata unavailable" unless row

      row.except("Z_PK", "Z_ENT", "Z_OPT", "ZASSET", "ZBITRATE", "ZCODEC")
    end

    def eligible!(asset)
      INACTIVE_FLAGS.each do |flag|
        raise Error, "Ineligible video flag #{flag}" if asset.fetch(flag) != 0
      end
      ANNOTATIONS.each do |field|
        raise Error, "Custom #{field} present" unless asset.fetch(field).nil?
      end

      name = asset.fetch("filename")
      raise Error, "Expected a MOV filename" unless MOV_NAME.match?(name)
      raise Error, "Previously compressed" if name.downcase.include?("compress")

      pk = asset.fetch("pk")
      detections = query(<<~SQL, pk, pk, pk)
        SELECT 1 FROM zdetectedface
        WHERE zassetforface = ? OR zassetfortemporaldetectedfaces = ? OR zassetfortorso = ?
        LIMIT 1
      SQL
      raise Error, "Video contains a detected face or person" unless detections.empty?
    end

    def timeline
      query(<<~SQL)
        SELECT a.zuuid AS id, a.zdatecreated AS taken
        FROM zasset a WHERE #{VISIBLE} ORDER BY a.zdatecreated, a.z_pk
      SQL
    end

    def sync
      path = @root.join("resources/cpl/cloudsync.noindex/storage/store.cloudphotodb")
      query(<<~SQL, path:).first
        SELECT (SELECT count(*) FROM outgoingResources) AS uploads,
               (SELECT count(*) FROM pushRepository WHERE class='CPLAssetChange' AND trashed=1) AS deletions,
               (SELECT count(*) FROM pushRepository) AS outgoing,
               (SELECT count(*) FROM pullQueue) AS incoming,
               datetime(lastSync+978307200, 'unixepoch','localtime') AS last_sync
        FROM scopes WHERE localIndex=1
      SQL
    end

    private

    def query(sql, *values, path: @database)
      SQLite3::Database.open(path.to_s, readonly: true, results_as_hash: true) do |db|
        db.execute(sql, values)
      end
    rescue SQLite3::Exception => e
      raise Error, "Could not read the Photos database. #{e.message}"
    end
  end

  class Timeline
    # Recently Deleted may have been emptied since an earlier replacement.
    # Completed journals identify the active copy without loading trashed assets.
    def self.check_order!(baseline, rows, jobs, pending_copy: nil)
      changes = {}
      jobs.each do |job|
        next unless job.fetch("phase") == "complete"

        changes[job.fetch("source").fetch("id")] = job.fetch("replacement")
      end
      expected = baseline.map { |id| changes.fetch(id, id) }
      actual = rows.map { |row| row.fetch("id") }
      if pending_copy
        raise Error, "Missing or duplicate pending copy" if actual.count(pending_copy) != 1

        actual.delete(pending_copy)
      end
      raise Error, "Library order changed" if actual != expected

      true
    end

    # Compare against a timeline with the old ID removed before any trash action.
    def self.slot(rows, id, excluding: nil)
      rows = rows.reject { |row| row.fetch("id") == excluding } if excluding
      index = rows.index { |row| row.fetch("id") == id }
      raise Error, "Missing from the full Library" unless index

      date = rows.fetch(index).fetch("taken")
      if !date || rows.count { |row| row.fetch("taken") == date } != 1
        raise Error, "Ambiguous capture time"
      end

      {
        "position" => index + 1,
        "total" => rows.size,
        "previous" => index.positive? ? rows[index - 1].fetch("id") : nil,
        "next" => rows[index + 1]&.fetch("id")
      }
    end
  end
end
