# frozen_string_literal: true

module PhotosCleaner
  # Read-only audit. Photos can sync a movie before analyzing its faces.
  class People < Library
    def compare(original_id, copy_id)
      raise Error, "Expected two distinct videos" if original_id == copy_id

      original = associations(asset(original_id))
      copy = associations(asset(copy_id))
      raise Error, "People associations differ" if original != copy

      original.size
    end

    private

    def associations(video)
      raise Error, "Video is in Recently Deleted" if video.fetch("trash") != 0

      key = video.fetch("pk")
      analysis = query("SELECT zfaceanalysisversion AS version FROM zadditionalassetattributes WHERE zasset = ?", key)
      raise Error, "Face analysis pending" unless analysis.first&.fetch("version").to_i.positive?

      rows = query(<<~SQL, key, key, key)
        SELECT DISTINCT p.zpersonuuid AS person,
               CASE WHEN length(trim(p.zdisplayname)) > 0 OR length(trim(p.zfullname)) > 0 THEN 1 ELSE 0 END AS named,
               f.zmanual AS manual, f.zhidden AS hidden,
               f.zpersonbeingkeyface AS key_face, p.zmergetargetperson AS merged
          FROM zdetectedface f
          LEFT JOIN zperson p ON p.z_pk IN (f.zpersonforface, f.zpersonfortorso, f.zpersonfortemporaldetectedfaces)
         WHERE f.zassetforface = ? OR f.zassetfortorso = ? OR f.zassetfortemporaldetectedfaces = ?
      SQL
      identities(rows)
    end

    def identities(rows)
      raise Error, "No People records" if rows.empty?

      rows.map do |row|
        raise Error, "Key face" if row.fetch("key_face")
        raise Error, "Merged person" if row.fetch("merged")
        raise Error, "Manual or hidden face" if row.fetch("manual") != 0 || row.fetch("hidden") != 0
        raise Error, "Unassigned face" if row.fetch("person").to_s.empty?

        row.values_at("person", "named")
      end.uniq.sort
    end
  end
end
