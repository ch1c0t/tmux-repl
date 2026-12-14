private def watch_keyboard(
  dispatcher : TmuxREPL::Keyboard::Dispatcher,
  terminal_mode : TmuxREPL::TerminalMode
) : Nil
  return unless terminal_mode.enable

  spawn do
    pending = [] of UInt8
    buffer = Bytes.new(128)

    begin
      loop do
        count = STDIN.read(buffer)
        break if count == 0

        count.times { |index| pending << buffer[index] }
        dispatch_keyboard_input(pending, dispatcher)
      end
      dispatch_keyboard_input(pending, dispatcher, flush: true)
    rescue IO::Error
      # The pane may close while the keyboard reader is waiting.
    ensure
      terminal_mode.restore
    end
  end
end

# Keep incomplete escape-sequence prefixes until the next read. This handles
# arrow and page-key sequences even when the PTY splits them across reads.
private def dispatch_keyboard_input(
  pending : Array(UInt8),
  dispatcher : TmuxREPL::Keyboard::Dispatcher,
  flush : Bool = false
) : Nil
  until pending.empty?
    input = String.build do |io|
      pending.each { |byte| io.write_byte(byte) }
    end

    if match = TmuxREPL::Keyboard.output_sequence_match(input)
      sequence, binding = match
      sequence.bytesize.times { pending.shift }
      dispatcher.enqueue(binding)
    elsif !flush && TmuxREPL::Keyboard.output_sequence_prefix?(input)
      break
    else
      dispatcher.enqueue(pending.shift.chr)
    end
  end
end


# Output has no command history of its own. Relay selection navigation to the
# Input frontend, which owns the authoritative history and publishes selection.
private def forward_navigation_to_input(action : TmuxREPL::Keyboard::Action) : Nil
  output_pane = Tmux::Pane.from_env
  input_pane = output_pane.window.panes.find do |candidate|
    candidate.pane_id != output_pane.pane_id
  end

  unless input_pane
    STDERR.puts "tmux.repl.output: could not find the Input pane for #{action}"
    return
  end

  key = action == TmuxREPL::Keyboard::Action::SelectPrevious ? "M-k" : "M-j"
  input_pane.send_keys(key, enter: false)
rescue ex
  STDERR.puts "tmux.repl.output: failed to forward #{action} to the Input pane: #{ex.message}"
end
