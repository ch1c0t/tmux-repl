# Connect to the event stream, render its events, and stay alive with the tmux session.
def run : Nil
  view = View.new
  Signal::WINCH.trap { view.render }
  prepare_startup
  event_queue : AMQP::Client::Queue? = nil
  consumer_tag : String? = nil
  dispatcher : TmuxREPL::Keyboard::Dispatcher? = nil
  terminal_mode = TmuxREPL::TerminalMode.new
  cursor_hidden = false

  begin
    channel = Global.amqp_channel
    channel.prefetch(32)

    update_startup_stage("declaring event stream")
    queue = TmuxREPL.stream_queue(channel, TmuxREPL.events_queue_name(@session_name))
    event_queue = queue
    shutdown = Channel(Nil).new(1)

    Process.on_terminate do |_reason|
      shutdown.send(nil)
    end

    update_startup_stage("subscribing to event stream")
    consumer_tag = queue.subscribe(
      no_ack: false,
      block: false,
      args: AMQ::Protocol::Table.new({"x-stream-offset" => "next"} of String => AMQ::Protocol::Field)
    ) do |message|
      handle_message(message, view)
    end

    on_action = ->(action : TmuxREPL::Keyboard::Action) do
      case action
      when TmuxREPL::Keyboard::Action::YankOutput
        yank_output(view)
      when TmuxREPL::Keyboard::Action::SelectPrevious, TmuxREPL::Keyboard::Action::SelectNext
        forward_navigation_to_input(action)
      else
        view.render if view.scroll(action)
      end
      nil
    end
    dispatcher = TmuxREPL::Keyboard::Dispatcher.new(@session_name, "output", queue, on_action)
    dispatcher.start

    STDOUT.print "\e[?25l"
    STDOUT.flush
    cursor_hidden = true

    view.render
    watch_keyboard(dispatcher, terminal_mode)
    mark_ready
    shutdown.receive
  rescue ex
    report_startup_failure(ex)
    exit 1
  ensure
    Signal::WINCH.reset
    begin
      dispatcher.try &.stop
    ensure
      terminal_mode.restore
      if cursor_hidden
        STDOUT.print "\e[?25h"
        STDOUT.flush
      end
      unsubscribe(event_queue, consumer_tag)
      cleanup_readiness
    end
  end
end
