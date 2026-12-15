# frozen_string_literal: true

module PhotosCleaner
  # The only Photos writes go through the running application. Arguments that
  # may include filenames are passed via argv, never built into AppleScript.
  class Photos
    def check_item!(asset)
      observed = tell(<<~APPLESCRIPT, media_id(asset.fetch("id")))
        set clip to media item id (item 1 of argv)
        if (count of (keywords of clip)) is not 0 then error "Keywords present"
        if name of clip is not missing value then error "Title present"
        if description of clip is not missing value then error "Caption present"
        return filename of clip
      APPLESCRIPT
      raise Error, "Wrong Photos library or filename changed" unless observed == asset.fetch("filename")
    end

    def import(file)
      result = tell(<<~APPLESCRIPT, file.to_s)
        set f to POSIX file (item 1 of argv) as alias
        set added to import {f} skip check duplicates yes
        if (count of added) is not 1 then error "Expected one new item"
        return id of item 1 of added
      APPLESCRIPT
      result.split("/").first
    end

    def add(id, album)
      tell(<<~APPLESCRIPT, media_id(id), album_id(album))
        set clip to media item id (item 1 of argv)
        set targetAlbum to album id (item 2 of argv)
        add {clip} to targetAlbum
      APPLESCRIPT
    end

    def create_selection(id)
      result = tell(<<~APPLESCRIPT, media_id(id))
        set targetAlbum to make new album named ("Verify original " & (item 1 of argv)'s text 1 thru 8)
        return id of targetAlbum
      APPLESCRIPT
      result.split("/").first
    end

    def trash(id, album)
      tell(<<~APPLESCRIPT, media_id(id), album_id(album))
        set expected to item 1 of argv
        set targetAlbum to album id (item 2 of argv)
        if (id of media items of targetAlbum) is not {expected} then error "Unexpected album membership"
        activate
        spotlight targetAlbum
        delay 1.5
        tell application "System Events" to tell process "Photos"
          if not frontmost then error "Photos lost focus"
          if name of window 1 does not start with "Verify original " then error "Unexpected window"
          keystroke "a" using command down
        end tell
        delay 0.6
        set picked to get selection
        if (count of picked) is not 1 then error "Select only the original"
        if (id of item 1 of picked) is not expected then error "Original ID mismatch"
        tell application "System Events" to tell process "Photos"
          if not frontmost then error "Photos lost focus"
          if name of window 1 does not start with "Verify original " then error "Unexpected window"
          if exists sheet 1 of window 1 then error "Unexpected dialog"
          key code 51 using command down
        end tell
      APPLESCRIPT
    end

    def cleanup(album, replacement)
      tell(<<~APPLESCRIPT, album_id(album), media_id(replacement))
        set targetAlbum to album id (item 1 of argv)
        if name of targetAlbum does not start with "Verify original " then error "Unexpected album"
        if (count of media items of targetAlbum) is not 0 then error "Selection album still contains items"
        delete targetAlbum
        spotlight (media item id (item 2 of argv))
      APPLESCRIPT
    end

    private

    def media_id(id)
      raise Error, "Invalid item" unless Library::UUID.match?(id)

      "#{id}/L0/001"
    end

    def album_id(id)
      raise Error, "Invalid album" unless Library::UUID.match?(id)

      "#{id}/L0/040"
    end

    def tell(script, *args)
      code = <<~APPLESCRIPT
        on run argv
          with timeout of 180 seconds
            tell application "Photos"
              #{script}
            end tell
          end timeout
        end run
      APPLESCRIPT
      PhotosCleaner.run("osascript", "-", *args, input: code).chomp
    end
  end
end
