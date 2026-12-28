# frozen_string_literal: true

# The Rakefile of the process that `TaskRunner` starts. It forks once for each task, before any Rakefile is loaded, so a
# task sees what a new `bundle exec rake` would. Do not require anything here: that would hide a missing require in a Rakefile.
requests = $stdin.dup.binmode
replies = $stdout.dup.binmode
$stdout.reopen($stderr)
answer = lambda do |value|
  Marshal.dump(value, replies)
  replies.flush
end

answer.call(true)
until requests.eof?
  name, directory, environment, output, error = Marshal.load(requests) # rubocop:disable Security/MarshalLoad -- TaskRunner writes the requests.
  pid = fork do
    [requests, replies].each(&:close)
    $stdin.reopen(File::NULL)
    $stdout.reopen(output, 'a')
    $stderr.reopen(error, 'a')
    $stderr.sync = true
    ENV.update(environment)
    Dir.chdir(directory)
    ARGV.replace([name])
    Rake.application = Rake::Application.new
    Rake.application.run
  end
  answer.call(Process.wait2(pid).last.success? == true)
end
exit
