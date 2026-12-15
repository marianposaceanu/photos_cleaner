# frozen_string_literal: true

module PhotosCleaner
  # FFmpeg's MOV muxer can drop the sample descriptions on Apple mebx tracks.
  # Keep the source movie, replacing only the video sample table and decoder
  # delay. Rebuild chunk offsets for every track as its payload is copied.
  class Movie
    class Box
      attr_reader :type, :data

      def initialize(type, data)
        @type = type
        @data = data
      end

      def bytes
        [data.bytesize + 8, type, data].pack("Na4a*")
      end

      def uint(offset)
        data.unpack1("@#{offset}N") || raise(Error, "Incomplete #{type} field")
      end

      def children
        parts = []
        offset = 0
        while offset < data.bytesize
          length = uint(offset)
          raise Error, "Bad #{type} child size" unless length.between?(8, data.bytesize - offset)

          parts << Box.new(data.byteslice(offset + 4, 4), data.byteslice(offset + 8, length - 8))
          offset += length
        end
        parts
      end

      def child(name, *rest)
        matches = children.select { |part| part.type == name }
        raise Error, "Expected one #{name} in #{type}" unless matches.one?

        rest.empty? ? matches.first : matches.first.child(*rest)
      end

      def transform(&block)
        Box.new(type, children.map { |part| block.call(part).bytes }.join)
      end

      def replace(name, *rest, with:)
        child(name)
        transform do |part|
          next part unless part.type == name

          rest.empty? ? with : part.replace(*rest, with: with)
        end
      end
    end

    TABLE = %w[mdia minf stbl].freeze
    MAX_SIZE = (1 << 32) - 1
    attr_reader :path, :moov, :header

    def initialize(path)
      @path = path
      @header = +"".b
      File.open(path, "rb") do |io|
        until io.eof?
          size, type = io.read(8).unpack("Na4")
          unless size && size >= 8 && size - 8 <= io.size - io.pos
            raise Error, "Unsupported or truncated top-level box"
          end

          case type
          when "mdat"
            raise Error, "Multiple media payloads" if @payload

            @payload = io.pos...(io.pos + size - 8)
            io.seek(size - 8, IO::SEEK_CUR)
          when "moov"
            raise Error, "Invalid movie header" if @moov || size > 128 * 1024 * 1024

            @moov = Box.new(type, io.read(size - 8))
          when "ftyp", "wide"
            raise Error, "Invalid file header" if size > 4096

            @header << Box.new(type, io.read(size - 8)).bytes
          when "free", "skip"
            io.seek(size - 8, IO::SEEK_CUR)
          else
            raise Error, "Unsupported top-level box #{type}"
          end
        end
      end
      raise Error, "Missing movie headers or payload" unless moov && @payload && !header.empty?
      raise Error, "Unsupported movie timing" unless moov.child("mvhd").data.getbyte(0).zero?
    end

    def timescale
      moov.child("mvhd").uint(12)
    end

    def write_with_video(encoded, destination)
      replacements = encoded.moov.children.select { |part| video?(part) }
      raise Error, "Expected a single video track" unless replacements.one? && timescale == encoded.timescale
      raise Error, "Expected one original video" unless moov.children.count { |part| video?(part) } == 1

      File.open(destination, "wbx", 0o600) do |out|
        out.write(header, [0, "mdat"].pack("Na4"))
        rebuilt = moov.transform do |track|
          next track unless track.type == "trak"

          if video?(track)
            video = replacements.first
            track = adjust_delay(track, video)
            table = encoded.copy_samples(video.child(*TABLE), out)
          else
            table = copy_samples(track.child(*TABLE), out)
          end
          track.replace(*TABLE, with: table)
        end
        length = out.pos - header.bytesize
        raise Error, "Movie exceeds 32-bit chunk offsets" if out.pos > MAX_SIZE

        out.write(rebuilt.bytes)
        out.seek(header.bytesize)
        out.write([length].pack("N"))
      end
    end

    protected

    def copy_samples(table, out)
      offsets = table.child("stco")
      chunks = offsets.data.byteslice(8..).unpack("N*")
      sizes = table.child("stsz")
      fixed = sizes.uint(4)
      count = sizes.uint(8)
      raise Error, "Malformed chunk table" unless chunks.size == offsets.uint(4) && chunks.any?
      raise Error, "Malformed sample table" if fixed.zero? && sizes.data.bytesize != 12 + count * 4

      schedule = table.child("stsc")
      entries = schedule.data.byteslice(8..).unpack("N*").each_slice(3).to_a
      raise Error, "Invalid sample schedule" unless entries.length == schedule.uint(4)

      runs = entries.to_h do |number, samples, description|
        raise Error, "Unsupported sample run" unless description == 1 && samples.positive?

        [number, samples]
      end

      index = 0
      per_chunk = nil
      positions = File.open(path, "rb") do |input|
        chunks.map.with_index(1) do |offset, number|
          per_chunk = runs.fetch(number, per_chunk)
          raise Error, "Invalid sample count" unless per_chunk && index + per_chunk <= count

          length = if fixed.positive?
                     fixed * per_chunk
                   else
                     sizes.data.byteslice(12 + index * 4, per_chunk * 4).unpack("N*").sum
                   end
          index += per_chunk
          unless @payload.cover?(offset) && offset + length <= @payload.end
            raise Error, "Chunk outside media payload"
          end
          position = out.pos
          raise Error, "Short sample read" unless IO.copy_stream(input, out, length, offset) == length

          position
        end
      end
      raise Error, "Lost samples" unless index == count

      updated = Box.new("stco", offsets.data.byteslice(0, 8) + positions.pack("N*"))
      table.replace("stco", with: updated)
    end

    private

    def video?(track)
      track.type == "trak" && track.child("mdia", "hdlr").data.byteslice(8, 4) == "vide"
    end

    def adjust_delay(original, encoded)
      # A single version-zero edit can compensate for reordered HEVC frames.
      timing = [original, encoded].map do |track|
        mdhd = track.child("mdia", "mdhd")
        raise Error, "Unsupported track timing" unless mdhd.data.getbyte(0).zero?

        mdhd.data.byteslice(12, 8)
      end
      raise Error, "Track timing changed" unless timing.uniq.one?

      old, fresh = [original, encoded].map do |track|
        edit = track.child("edts", "elst")
        unless edit.data.bytesize == 20 && edit.uint(0).zero? && edit.uint(4) == 1 && edit.uint(16) == 65_536
          raise Error, "Unsupported edit list"
        end
        edit
      end
      raise Error, "Trimmed video or changed duration" unless old.uint(12).zero? && old.uint(8) == fresh.uint(8)

      original.replace("edts", "elst", with: fresh)
    end
  end
end
