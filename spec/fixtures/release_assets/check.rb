# frozen_string_literal: true

# Checks the retained copies of the fixture's release assets and logs each check.
directory, version = ARGV
abort 'not retained' unless File.basename(directory) == 'release-assets'
abort 'wrong version' unless File.read(File.join(directory, 'example-installer.sh')) == "echo #{version}\n"
File.open(File.join(directory, '..', 'checks.log'), 'a') { |file| file.puts(version) }
