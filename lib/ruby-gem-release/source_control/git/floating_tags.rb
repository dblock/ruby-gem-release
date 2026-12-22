# frozen_string_literal: true

require_relative '../../version/floating_tags'

module RubyGemRelease
  module SourceControl
    class Git
      # Moves the floating tags of a stable release on the remote, and keeps fetches working after they move.
      module FloatingTags
        # A tag on the remote: the object the ref names, and the commit it resolves to.
        Ref = Struct.new(:object, :commit)

        # Moves the floating tags of a released version to its release commit, the current one, and returns their names.
        # A tag moves only to the highest release of its line, and each push holds a lease on the value that was read.
        def move_floating_tags!(version, kinds)
          commit = head
          raise "Remote release tag #{tag_name(version)} does not point at the release commit." unless remote_tag(version) == commit

          tags = remote_refs
          current, others = Version::FloatingTags.names(version, kinds).partition { |name| tags[name]&.commit == commit }
          behind = others.select { |name| advances?(tags, name, version) }
          push_floating_tags(behind, tags, commit)
          (current + behind).sort
        end

        private

        def remote_refs
          run('ls-remote', '--tags', @remote).lines.map(&:split).each_with_object({}) do |(object, ref), tags|
            name = ref.delete_prefix('refs/tags/')
            if name.end_with?('^{}')
              tags.fetch(name.delete_suffix('^{}')).commit = object
            else
              tags[name] = Ref.new(object, object)
            end
          end
        end

        def advances?(tags, name, version)
          released = releases(tags, name)
          current = tags[name]
          raise "Floating tag #{name} points at a commit without a #{name} release tag; inspect it before moving it." if current && released.none? { |_, commit| commit == current.commit }

          released.map(&:first).max <= Gem::Version.new(version)
        end

        # The version and commit of each release tag of a floating tag's line, such as v1.x.y for v1.
        def releases(tags, name)
          line = /\Av(#{Regexp.escape(name.delete_prefix('v'))}(?:\.(?:0|[1-9]\d*)){#{2 - name.count('.')}})\z/
          tags.filter_map { |tag, ref| [Gem::Version.new(line.match(tag)[1]), ref.commit] if line.match?(tag) }
        end

        def push_floating_tags(names, tags, commit)
          return if names.empty?

          leases = names.map { |name| "--force-with-lease=refs/tags/#{name}:#{tags[name]&.object}" }
          run('push', '--atomic', *leases, @remote, *names.map { |name| "#{commit}:refs/tags/#{name}" })
          names.each { |name| run('update-ref', "refs/tags/#{name}", commit) }
        end

        # Git refuses to fetch tags over a local tag that moved on the remote, so a fetch that fails this way
        # is repeated with the floating tags, and only them, updated.
        def fetch_tags
          run('fetch', @remote, branch, '--tags')
        rescue RuntimeError => e
          moved = remote_refs.keys.grep(Version::FloatingTags::NAME)
          raise e if moved.empty?

          run('fetch', @remote, branch, '--tags', *moved.map { |name| "+refs/tags/#{name}:refs/tags/#{name}" })
        end
      end
    end
  end
end
