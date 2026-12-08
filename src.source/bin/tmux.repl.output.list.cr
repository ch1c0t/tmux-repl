require "../output"

unless session_name = ARGV[0]?
  STDERR.puts "Usage: tmux.repl.output.list SESSION"
  exit 2
end

Output::Runner.new(session_name, :list).run
