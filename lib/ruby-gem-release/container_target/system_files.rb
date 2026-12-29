# frozen_string_literal: true

require 'rubygems/package'
require 'stringio'
require 'zlib'
require_relative 'error'
require_relative 'system_links'

module RubyGemRelease
  class ContainerTarget
    # The files of an image that name its operating system and packages, as a container sees them:
    # later layers replace and remove the files of earlier ones.
    class SystemFiles
      # The first often links to the second, and is used when it is a file.
      OS_RELEASE = %w[etc/os-release usr/lib/os-release].freeze
      # The second is the path of systems whose `lib` links to `usr/lib`.
      APK = %w[lib/apk/db/installed usr/lib/apk/db/installed].freeze
      DPKG = 'var/lib/dpkg/status'
      # Images without a package manager have one file for each package here.
      DPKG_DIRECTORY = 'var/lib/dpkg/status.d'
      # The databases of `rpm` and `pacman`, which this library cannot read.
      UNREADABLE = %w[var/lib/rpm usr/lib/sysimage/rpm var/lib/pacman/local].freeze
      # The most bytes that one of these files, and all of them in an image, may hold. A layer can compress a huge file to a few bytes.
      FILE_LIMIT = 64 * 1024 * 1024
      TOTAL_LIMIT = 256 * 1024 * 1024
      # Records of a tar archive that only describe other entries. The first and third can name the next entry.
      DESCRIPTIONS = %w[x g L K].freeze
      REMOVED = '.wh.'
      # Removes everything that earlier layers have in its directory.
      OPAQUE = '.wh..wh..opq'

      class Damaged < StandardError; end

      # A symbolic or hard link in the place of a file, with the path that it leads to.
      Link = Data.define(:target)

      # Contents or a link by path. An unreadable database has empty contents.
      def self.read(image, name, **)
        files = new(name, **)
        image.layers.each { |layer| files.apply(layer) }
        files.to_h
      rescue Damaged, Gem::Package::Error, Zlib::Error, ArgumentError, EOFError
        raise Error, "#{name}: an image layer is damaged."
      end

      def self.unreadable?(path)
        path.start_with?(*UNREADABLE.map { |directory| "#{directory}/" })
      end

      def initialize(name, file_limit: FILE_LIMIT, total_limit: TOTAL_LIMIT)
        @name = name
        @file_limit = file_limit
        @remaining = @total_limit = total_limit
        @files = {}
        @links = SystemLinks.new([*OS_RELEASE, *APK, DPKG, DPKG_DIRECTORY, *UNREADABLE])
      end

      # What a layer removes is only in earlier layers, so its own files are added last.
      def apply(layer)
        added = {}
        each_entry(tar(layer)) { |path, entry| apply_entry(path, entry, added) }
        @files.merge!(added)
      end

      # A database whose directory links to an unknown place is a link too, because its files were not read.
      def to_h
        @files.merge(@links.unknown(ignore_shared: @files.empty?).transform_values { |target| Link.new(target: target) })
      end

      private

      # `TarReader` accepts anything as a header, so this checks for whole records.
      def tar(layer)
        bytes = Zlib::GzipReader.zcat(StringIO.new(layer.bytes))
        raise Damaged unless (bytes.bytesize % 512).zero?

        StringIO.new(bytes)
      end

      def each_entry(io)
        long_name = nil
        Gem::Package::TarReader.new(io).each do |entry|
          raise Damaged if entry.header.size > io.size - io.pos
          next long_name = described_name(entry) || long_name if DESCRIPTIONS.include?(entry.header.typeflag)

          yield normalized(long_name || entry.full_name), entry
          long_name = nil
        end
      end

      # The name that a record gives the next entry, or nil.
      def described_name(entry)
        case entry.header.typeflag
        when 'x' then contents(entry)[/^\d+ path=(.*)$/, 1]
        when 'L' then contents(entry).delete_suffix("\0")
        end
      end

      def apply_entry(path, entry, added)
        directory, _, name = path.rpartition('/')
        directory = @links.resolve(directory)
        return remove_below(directory) if name == OPAQUE
        return remove(join(directory, name.delete_prefix(REMOVED))) if name.start_with?(REMOVED)

        path = join(directory, name)
        entry.directory? ? remove_file(path) : replace(path, entry, added)
      end

      # A file or link can also take the place of a directory.
      def replace(path, entry, added)
        remove(path)
        @links.add(path, entry.header.linkname) if entry.symlink?
        kept = kept(path, entry)
        added[path] = kept if kept
      end

      # What the operating system is read from, or nil.
      def kept(path, entry)
        if self.class.unreadable?(path)
          # Empty files, such as locks, are no database.
          '' unless file?(entry) && !entry.header.size.positive?
        elsif read?(path)
          file?(entry) ? contents(entry) : link(path, entry)
        end
      end

      def link(path, entry)
        # The target of a hard link starts at the root.
        Link.new(target: entry.symlink? ? @links.target(path, entry.header.linkname) : normalized(entry.header.linkname))
      end

      # The size is in the header, so a file that is too large is never read.
      def contents(entry)
        size = entry.header.size
        raise Error, "#{@name}: #{entry.full_name} in an image layer holds more than #{@file_limit} bytes." if size > @file_limit

        @remaining -= size
        raise Error, "#{@name}: the operating system files in the image layers hold more than #{@total_limit} bytes." if @remaining.negative?

        entry.read.to_s.dup.force_encoding(Encoding::UTF_8).scrub
      end

      # Old archives have no type for files.
      def file?(entry)
        entry.file? || ['', "\0"].include?(entry.header.typeflag)
      end

      def read?(path)
        return true if [*OS_RELEASE, *APK, DPKG].include?(path)

        directory, _, name = path.rpartition('/')
        directory == DPKG_DIRECTORY && !name.end_with?('.md5sums')
      end

      def remove(path)
        remove_below(path)
        remove_file(path)
      end

      # A directory takes the place of a file or link, and keeps what an earlier directory has.
      def remove_file(path)
        @files.delete(path)
        @links.delete(path)
      end

      def remove_below(directory)
        @files.delete_if { |path, _| directory.empty? || path.start_with?("#{directory}/") }
        @links.delete_below(directory)
      end

      def join(directory, name)
        directory.empty? ? name : "#{directory}/#{name}"
      end

      def normalized(path)
        path.b.split('/').reject { |part| ['', '.'].include?(part) }.join('/')
      end
    end
  end
end
