# frozen_string_literal: true

require 'digest'
require 'json'
require 'rubygems/package'
require 'stringio'
require 'zlib'
require_relative 'error'

module RubyGemRelease
  class ContainerTarget
    # Reads a `docker save` archive, or an OCI layout that keeps manifest.json, and builds the
    # OCI documents that describe its one image. The same file always gives the same documents.
    class Archive
      CONFIG_TYPE = 'application/vnd.oci.image.config.v1+json'
      LAYER_TYPE = 'application/vnd.oci.image.layer.v1.tar+gzip'
      MANIFEST_TYPE = 'application/vnd.oci.image.manifest.v1+json'
      INDEX_TYPE = 'application/vnd.oci.image.index.v1+json'
      # The most bytes an image file, or one of its layers, may hold once uncompressed.
      LIMIT = 2 * 1024 * 1024 * 1024
      GZIP = "\x1F\x8B".b.freeze
      ZSTD = "\x28\xB5\x2F\xFD".b.freeze
      # A gzip header without a time or a file name, and with a fixed operating system byte.
      GZIP_HEADER = "\x1F\x8B\x08\x00\x00\x00\x00\x00\x00\x03".b.freeze

      # A blob or manifest that a registry stores under the digest of its bytes.
      Blob = Data.define(:media_type, :bytes, :digest) do
        def self.of(media_type, bytes)
          new(media_type: media_type, bytes: bytes, digest: "sha256:#{Digest::SHA256.hexdigest(bytes)}")
        end

        def descriptor
          { 'mediaType' => media_type, 'digest' => digest, 'size' => bytes.bytesize }
        end

        def inspect
          "#<#{self.class.name} #{media_type} #{digest}>"
        end
      end

      Image = Data.define(:config, :layers, :platform) do
        def manifest
          document = { 'schemaVersion' => 2, 'mediaType' => MANIFEST_TYPE, 'config' => config.descriptor, 'layers' => layers.map(&:descriptor) }
          Blob.of(MANIFEST_TYPE, JSON.generate(document))
        end

        # The blobs a registry must hold before it accepts the manifest.
        def blobs
          [config, *layers]
        end
      end

      # The index of the images, one manifest per platform, in a fixed order.
      def self.index(images)
        entries = images.sort_by { |image| JSON.generate(image.platform) }
        refuse_shared_platform!(entries)
        manifests = entries.map { |image| image.manifest.descriptor.merge('platform' => image.platform) }
        Blob.of(INDEX_TYPE, JSON.generate({ 'schemaVersion' => 2, 'mediaType' => INDEX_TYPE, 'manifests' => manifests }))
      end

      def self.refuse_shared_platform!(entries)
        duplicate = entries.each_cons(2).find { |one, other| one.platform == other.platform }
        raise Error, "Two container images are for the platform #{duplicate.first.platform.values.join('/')}." if duplicate
      end
      private_class_method :refuse_shared_platform!

      def self.read(path, limit: LIMIT)
        new(path, limit: limit).image
      end

      def initialize(path, limit: LIMIT)
        @path = path
        @name = File.basename(path)
        @limit = limit
      end

      def image
        @files = entries
        listed = json('manifest.json')
        raise Error, "#{@name}: manifest.json does not list exactly one image." unless listed.is_a?(Array) && listed.size == 1 && listed.first.is_a?(Hash)

        build_image(listed.first)
      end

      private

      def build_image(listed)
        config_name = listed['Config']
        raise Error, "#{@name}: manifest.json names no configuration file." unless config_name.is_a?(String)

        config = json(config_name)
        check_config_name!(config_name)
        Image.new(config: Blob.of(CONFIG_TYPE, file(config_name)), layers: layers(listed['Layers'], diff_ids(config)), platform: platform(config))
      end

      def platform(config)
        fields = config.is_a?(Hash) ? config : {}
        platform = %w[os architecture variant].to_h { |key| [key, fields[key]] }.compact
        return platform if platform.key?('os') && platform.key?('architecture') && platform.values.all? { |value| named?(value) }

        raise Error, "#{@name}: the configuration names no operating system or architecture."
      end

      def named?(value)
        value.is_a?(String) && !value.empty?
      end

      def diff_ids(config)
        ids = config.is_a?(Hash) && config['rootfs'].is_a?(Hash) ? config['rootfs']['diff_ids'] : nil
        ids.is_a?(Array) ? ids : []
      end

      # A name that holds a digest, as `<hex>.json` and `blobs/sha256/<hex>` do, must match the file.
      def check_config_name!(name)
        expected = name[%r{\Ablobs/sha256/(\h{64})\z}, 1] || name[/\A(\h{64})\.json\z/, 1]
        return unless expected && Digest::SHA256.hexdigest(file(name)) != expected.downcase

        raise Error, "#{@name}: the configuration #{name} has another digest than its name."
      end

      def layers(names, diff_ids)
        raise Error, "#{@name}: manifest.json lists no layer file names." unless names.is_a?(Array) && names.all?(String)
        raise Error, "#{@name}: the configuration has #{diff_ids.size} layer digests for #{names.size} layers." unless names.size == diff_ids.size

        names.zip(diff_ids).map { |name, diff_id| layer(name, diff_id) }
      end

      # An OCI layout keeps layers compressed, and the registry gets those bytes as they are.
      def layer(name, diff_id)
        stored = file(name)
        compressed = stored.start_with?(GZIP)
        raise Error, "#{@name}: the layer #{name} is compressed with zstd, which is not supported." if stored.start_with?(ZSTD)

        tar = compressed ? decompress(stored, name) : stored
        raise Error, "#{@name}: the layer #{name} has another digest than the configuration lists." unless diff_id == "sha256:#{Digest::SHA256.hexdigest(tar)}"

        Blob.of(LAYER_TYPE, compressed ? stored : compress(tar))
      end

      def decompress(stored, name)
        gunzip(StringIO.new(stored), "the layer #{name}")
      rescue Zlib::Error
        raise Error, "#{@name}: the layer #{name} is damaged."
      end

      # Reads every member of a gzip stream, as eStargz has several, and fails on trailing bytes.
      def gunzip(io, what)
        data = ''.b
        loop do
          unused = gunzip_member(io, data, what)
          io.seek(-unused, IO::SEEK_CUR)
          return data if io.eof?
        end
      end

      # Appends one member and returns the number of bytes read past its end.
      def gunzip_member(io, data, what)
        reader = Zlib::GzipReader.new(io)
        while (chunk = reader.read(1 << 20))
          data << chunk
          raise Error, "#{@name}: #{what} holds more than #{@limit} bytes." if data.bytesize > @limit
        end
        unused = reader.unused.to_s.bytesize
        reader.finish
        unused
      end

      def compress(tar)
        deflate = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
        body = deflate.deflate(tar, Zlib::FINISH)
        deflate.close
        GZIP_HEADER + body + [Zlib.crc32(tar), tar.bytesize & 0xffffffff].pack('VV')
      end

      def json(name)
        JSON.parse(file(name))
      rescue JSON::ParserError
        raise Error, "#{@name}: #{name} is not JSON."
      end

      def file(name)
        path = name.delete_prefix('./')
        @files.fetch(@links.fetch(path, path)) { raise Error, "#{@name}: the image file holds no #{name}." }
      end

      # Every regular file of the archive by path.
      def entries
        File.open(@path, 'rb') do |io|
          gzip = io.read(2) == GZIP
          io.rewind
          read_tar(gzip ? StringIO.new(gunzip(io, 'the image file')) : io)
        end
      rescue Error
        raise
      rescue StandardError
        raise Error, "#{@name}: the image file is not a readable tar archive."
      end

      def read_tar(io)
        files = {}
        @links = {}
        remaining = @limit
        Gem::Package::TarReader.new(io).each do |entry|
          link(entry) if entry.symlink?
          remaining = take(files, entry, remaining) if entry.file?
        end
        files
      end

      # The header gives the size before any byte is read, so an oversized file is never held.
      def take(files, entry, remaining)
        remaining -= entry.header.size
        raise Error, "#{@name}: the image file holds more than #{@limit} bytes." if remaining.negative?

        add(files, entry)
        remaining
      end

      # Docker before 25 links a repeated layer to its first copy. A link only names another file of the archive.
      def link(entry)
        path = entry.full_name.delete_prefix('./')
        @links[path] = File.absolute_path(entry.header.linkname, File.join('/', File.dirname(path))).delete_prefix('/')
      end

      def add(files, entry)
        path = entry.full_name.delete_prefix('./')
        raise Error, "#{@name}: the image file holds #{path} twice." if files.key?(path)

        bytes = entry.read.to_s.b
        raise Error, "#{@name}: the image file is damaged." unless bytes.bytesize == entry.header.size

        files[path] = bytes
      end
    end
  end
end
