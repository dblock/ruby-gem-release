# frozen_string_literal: true

require 'zlib'

module RubyGemRelease
  class Download
    # A minimal ZIP reader for GitHub Actions artifacts, using only the standard library.
    # It reads the central directory, supports stored and deflated entries, verifies
    # checksums, and rejects encrypted, ZIP64, and multi-disk archives.
    # Each method unpacks one fixed-layout ZIP record, which is clearer kept whole.
    module Zip
      Entry = Data.define(:name, :mode, :directory, :data)

      END_OF_DIRECTORY = "PK\x05\x06".b
      CENTRAL_HEADER = "PK\x01\x02".b
      LOCAL_HEADER = "PK\x03\x04".b
      REGULAR = 0o100000
      FILE_TYPE = 0o170000

      module_function

      # Yields every entry in central directory order; a malformed archive raises.
      def each_entry(bytes, limit:)
        bytes = bytes.b unless bytes.encoding == Encoding::BINARY
        total = 0
        central_entries(bytes).each do |header|
          total += header.fetch(:size)
          raise ArgumentError, 'ZIP expands beyond the download limit' if total > limit

          yield read_entry(bytes, header)
        end
      end

      # Writes a stored ZIP of { name => content } or { name => [content, mode] } entries; names ending in / are directories.
      def write(entries)
        archive(entries, false)
      end

      # Writes the same entries deflated.
      def write_deflated(entries)
        archive(entries, true)
      end

      def archive(entries, deflate) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
        local = +''.b
        central = +''.b
        entries.each do |name, value|
          content, mode = value.is_a?(Array) ? value : [value, nil]
          content = content.to_s.b
          mode ||= name.end_with?('/') ? 0o40755 : 0o100644
          data = deflate ? Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS).then { |zip| zip.deflate(content, Zlib::FINISH) } : content
          fields = [deflate ? 8 : 0, 0, 0, Zlib.crc32(content), data.bytesize, content.bytesize, name.bytesize, 0]
          central << CENTRAL_HEADER << [0x031e, 20, 0, *fields, 0, 0, 0, mode << 16, local.bytesize].pack('vvvvvvVVVvvvvvVV') << name.b
          local << LOCAL_HEADER << [20, 0, *fields].pack('vvvvvVVVvv') << name.b << data
        end
        local + central + END_OF_DIRECTORY + [0, 0, entries.size, entries.size, central.bytesize, local.bytesize, 0].pack('vvvvVVv')
      end

      def central_entries(bytes) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength
        position = bytes.rindex(END_OF_DIRECTORY, [bytes.bytesize - 22, 0].max)
        raise ArgumentError, 'not a ZIP archive' unless position && bytes.bytesize >= position + 22

        disk, start_disk, _disk_count, count, size, offset = bytes.byteslice(position + 4, 16).unpack('vvvvVV')
        raise ArgumentError, 'multi-disk and ZIP64 archives are not supported' unless disk.zero? && start_disk.zero? && count != 0xFFFF && offset != 0xFFFFFFFF
        raise ArgumentError, 'ZIP central directory is truncated' if offset + size > position

        cursor = offset
        Array.new(count) do
          header = central_header(bytes, cursor)
          cursor = header.delete(:next)
          header
        end
      end

      def central_header(bytes, cursor) # rubocop:disable Metrics/AbcSize
        raise ArgumentError, 'ZIP central directory is invalid' unless bytes.byteslice(cursor, 4) == CENTRAL_HEADER && bytes.bytesize >= cursor + 46

        flags, method, _time, _date, crc, compressed, size, name_length, extra_length, comment_length = bytes.byteslice(cursor + 8, 26).unpack('vvvvVVVvvv')
        attributes, local = bytes.byteslice(cursor + 38, 8).unpack('VV')
        name = bytes.byteslice(cursor + 46, name_length).to_s
        raise ArgumentError, 'ZIP entry name is truncated' unless name.bytesize == name_length
        raise ArgumentError, 'encrypted ZIP entries are not supported' if flags.anybits?(1)
        raise ArgumentError, 'ZIP64 entries are not supported' if [compressed, size, local].include?(0xFFFFFFFF)

        { name: name.force_encoding(Encoding::UTF_8), method: method, crc: crc, compressed: compressed, size: size, mode: attributes >> 16, local: local,
          next: cursor + 46 + name_length + extra_length + comment_length }
      end

      def read_entry(bytes, header) # rubocop:disable Metrics/AbcSize
        local = header.fetch(:local)
        raise ArgumentError, 'ZIP local header is invalid' unless bytes.byteslice(local, 4) == LOCAL_HEADER && bytes.bytesize >= local + 30

        name_length, extra_length = bytes.byteslice(local + 26, 4).unpack('vv')
        start = local + 30 + name_length + extra_length
        compressed = bytes.byteslice(start, header.fetch(:compressed)).to_s
        raise ArgumentError, 'ZIP entry is truncated' unless compressed.bytesize == header.fetch(:compressed)

        directory = header.fetch(:name).end_with?('/')
        data = directory ? '' : inflate(compressed, header)
        Entry.new(name: header.fetch(:name), mode: header.fetch(:mode), directory: directory, data: data)
      end

      def inflate(compressed, header)
        data = case header.fetch(:method)
               when 0 then compressed
               when 8 then raw_inflate(compressed, header.fetch(:size))
               else raise ArgumentError, "ZIP compression method #{header.fetch(:method)} is not supported"
               end
        raise ArgumentError, 'ZIP entry size or CRC-32 differs' unless data.bytesize == header.fetch(:size) && Zlib.crc32(data) == header.fetch(:crc)

        data
      end

      def raw_inflate(compressed, size)
        inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
        data = +''.b
        inflater.inflate(compressed) { |chunk| raise ArgumentError, 'ZIP entry expands beyond its size' if (data << chunk).bytesize > size }
        data
      rescue Zlib::Error
        raise ArgumentError, 'ZIP entry is not valid deflate data'
      ensure
        inflater&.close
      end

      # Whether external attributes mark an entry as something other than a regular file or directory, such as a symbolic link.
      def special?(entry)
        type = entry.mode & FILE_TYPE
        !type.zero? && type != (entry.directory ? 0o040000 : REGULAR)
      end
    end
  end
end
