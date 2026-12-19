# frozen_string_literal: true

# Builds the fixture's release assets, counting runs so a spec can check that retries reuse them.
require 'fileutils'
FileUtils.mkdir_p('dist')
count = File.exist?('dist/count') ? File.read('dist/count').to_i : 0
File.write('dist/count', (count + 1).to_s)
File.write('dist/example-installer.sh', "echo #{File.read('lib/example/version.rb')[/\d+\.\d+\.\d+/]}\n")
