@queue : Queue(KeyPress)
@state_mutex : Sync::Mutex
@finished : Channel(Nil)
@trace : Trace
@on_action : Proc(Action, Nil)?
@started = false
@stopped = false
@joined = false

def initialize(
  @session_name : String,
  @pane : String,
  @events : AMQP::Client::Queue,
  @on_action : Proc(Action, Nil)? = nil
)
  @queue = Queue(KeyPress).new
  @state_mutex = Sync::Mutex.new
  @finished = Channel(Nil).new(1)
  @trace = Trace.new(@session_name, @pane)
end

def start : Nil
  @state_mutex.synchronize do
    raise "Keyboard dispatcher has already been started or stopped" if @started || @stopped
    @started = true
  end

  spawn { consume }
  nil
end

# Queue every character before Reply edits it or Output reads the next one.
def enqueue(character : Char) : Action?
  action = Keyboard.action_for(character)
  if @pane == "input" && (character == '\r' || character == '\n')
    action = Action::SubmitInput
  end
  press = KeyPress.new(character, action)

  @state_mutex.synchronize do
    @queue.push(press) unless @stopped
  end

  action
end

# Queue a parsed key sequence after its handler has decided what to do with it.
def enqueue(binding : SequenceBinding) : Action
  press = KeyPress.new(binding.label, binding.action)
  @state_mutex.synchronize do
    @queue.push(press) unless @stopped
  end
  binding.action
end

# Close the queue and wait for the consumer to drain all pending characters.
def stop : Nil
  should_wait = @state_mutex.synchronize do
    unless @stopped
      @stopped = true
      @queue.close
    end

    wait = @started && !@joined
    @joined = true if wait
    wait
  end

  @finished.receive if should_wait
end

private def consume : Nil
  loop do
    dispatch(@queue.pop)
  end
rescue ex
  unless @queue.closed?
    STDERR.puts "tmux.repl.#{@pane}: keyboard dispatcher stopped: #{ex.message}"
    @state_mutex.synchronize do
      @stopped = true
      @queue.close unless @queue.closed?
    end
  end
ensure
  @trace.close
  @finished.send(nil)
end

private def dispatch(press : KeyPress) : Nil
  action = press.action
  action_name = action ? action.to_s : (@pane == "input" ? "reply_input" : "none")

  result = case action
           when Action::ToggleOutputView
             begin
               TmuxREPL.publish_event(@events, "toggle_view", @session_name, 0_u64)
               "published"
             rescue ex
               STDERR.puts "tmux.repl.#{@pane}: failed to publish #{action}: #{ex.message}"
               "publish_failed"
             end
           when Action::ToggleOutputList
             begin
               TmuxREPL.publish_event(@events, "toggle_list_view", @session_name, 0_u64)
               "published"
             rescue ex
               STDERR.puts "tmux.repl.#{@pane}: failed to publish #{action}: #{ex.message}"
               "publish_failed"
             end
           when Action::ToggleOutputWrap
             begin
               TmuxREPL.publish_event(@events, "toggle_wrap", @session_name, 0_u64)
               "published"
             rescue ex
               STDERR.puts "tmux.repl.#{@pane}: failed to publish #{action}: #{ex.message}"
               "publish_failed"
             end
           when Action::ToggleOutputZoom
             begin
               TmuxREPL.publish_event(
                 @events, "toggle_output_zoom", @session_name, 0_u64,
                 requesting_pane: ENV["TMUX_PANE"]?
               )
               "published"
             rescue ex
               STDERR.puts "tmux.repl.#{@pane}: failed to publish #{action}: #{ex.message}"
               "publish_failed"
             end
           when Action::YankOutput
             if @pane == "input"
               begin
                 TmuxREPL.publish_event(@events, "yank_output", @session_name, 0_u64)
                 "published"
               rescue ex
                 STDERR.puts "tmux.repl.input: failed to publish #{action}: #{ex.message}"
                 "publish_failed"
               end
             else
               @on_action.try &.call(action.not_nil!)
               "handled_by_output_view"
             end
           when Action::SelectPrevious, Action::SelectNext
             if @pane == "input"
               "handled_by_input_reader"
             elsif callback = @on_action
               callback.call(action.not_nil!)
               "forwarded_to_input_pane"
             else
               "ignored"
             end
           when Action::ScrollUp, Action::ScrollDown, Action::ScrollPageUp, Action::ScrollPageDown,
                Action::ScrollHorizontalLeft, Action::ScrollHorizontalRight,
                Action::ScrollHorizontalStart, Action::ScrollHorizontalEnd
             if @pane == "input"
               begin
                 TmuxREPL.publish_event(
                   @events, "scroll", @session_name, 0_u64, action: action.not_nil!.to_s
                 )
                 "published"
               rescue ex
                 STDERR.puts "tmux.repl.input: failed to publish #{action}: #{ex.message}"
                 "publish_failed"
               end
             else
               @on_action.try &.call(action.not_nil!)
               "handled_by_output_view"
             end
           when Action::SubmitInput
             "handled_by_reply"
           else
             @pane == "input" ? "handled_by_reply" : "ignored"
           end

  @trace.record(press, action_name, result)
end
