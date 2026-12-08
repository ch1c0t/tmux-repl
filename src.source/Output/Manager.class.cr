@session_name : String
@state : TmuxREPL::State
@manager : Interms::Manager
@zoom_return_pane_id : String?

def initialize(@session_name : String)
  @state = TmuxREPL::State.open(@session_name)
  @manager = Interms::Manager.new
  @zoom_return_pane_id = nil

  @manager.add(
    "transcript",
    command: [companion_executable("tmux.repl.output.transcript"), @session_name]
  )
  @manager.add(
    "list",
    command: [companion_executable("tmux.repl.output.list"), @session_name]
  )
end

def run : Nil
  prepare_startup
  event_queue : AMQP::Client::Queue? = nil
  consumer_tag : String? = nil

  begin
    channel = Global.amqp_channel
    channel.prefetch(32)

    update_startup_stage("declaring event stream")
    queue = TmuxREPL.stream_queue(channel, TmuxREPL.events_queue_name(@session_name))
    event_queue = queue

    update_startup_stage("subscribing to global output actions")
    consumer_tag = queue.subscribe(
      no_ack: false,
      block: false,
      args: AMQ::Protocol::Table.new({"x-stream-offset" => "next"} of String => AMQ::Protocol::Field)
    ) do |message|
      handle_message(message)
    end

    update_startup_stage("starting transcript and list views")
    @manager.start
    wait_for_views
    mark_ready

    Interms::Frontend.new(@manager).run
  rescue ex
    report_startup_failure(ex)
    exit 1
  ensure
    unsubscribe(event_queue, consumer_tag)
    @manager.stop
    cleanup_readiness
  end
end

private def companion_executable(name : String) : String
  if PROGRAM_NAME.includes?("/")
    sibling = File.expand_path(File.join(File.dirname(PROGRAM_NAME), name))
    return sibling if File.executable?(sibling)
  end

  if path = ENV["PATH"]?
    path.split(':').each do |directory|
      next if directory.empty?
      candidate = File.join(directory, name)
      return candidate if File.executable?(candidate)
    end
  end

  raise "Could not find companion executable #{name.inspect} beside #{PROGRAM_NAME.inspect} or on PATH"
end

private def wait_for_views : Nil
  deadline = Time.instant + 15.seconds
  components = {"transcript", "list"}

  loop do
    ready = components.all? { |component| File.exists?(@state.path("output.#{component}.pid")) }
    return if ready

    components.each do |component|
      error_path = @state.path("output.#{component}.error")
      raise File.read(error_path) if File.exists?(error_path)

      if session = @manager.session(component)
        case session.state
        when :failed, :exited, :stopped
          detail = session.error || session.state.to_s
          raise "Output #{component} view stopped before becoming ready: #{detail}"
        end
      end
    end

    if Time.instant >= deadline
      missing = components.reject { |component| File.exists?(@state.path("output.#{component}.pid")) }
      raise "Timed out waiting for output views to become ready: #{missing.join(", ")}"
    end

    sleep 10.milliseconds
  end
end

private def handle_message(message : AMQP::Client::DeliverMessage) : Nil
  begin
    data = JSON.parse(message.body_io.to_s)
    case data["type"].as_s
    when "toggle_list_view"
      active = @manager.active_name
      @manager.select(active == "list" ? "transcript" : "list")
    when "toggle_output_zoom"
      toggle_output_zoom(data)
    end
    message.ack
  rescue ex
    STDERR.puts "tmux.repl.output: invalid global event: #{ex.message}"
    begin
      message.reject(requeue: false)
    rescue
    end
  end
end

private def toggle_output_zoom(data : JSON::Any) : Nil
  pane = Tmux::Pane.from_env
  zoomed = pane.display_message("\#{window_zoomed_flag}") == "1"

  if zoomed
    pane.run!("resize-pane", "-Z", "-t", pane.pane_id)
    if return_pane_id = @zoom_return_pane_id
      pane.run!("select-pane", "-t", return_pane_id)
    end
    @zoom_return_pane_id = nil
  else
    @zoom_return_pane_id = data["requesting_pane"]?.try(&.as_s)
    pane.select
    pane.run!("resize-pane", "-Z", "-t", pane.pane_id)
  end
end

private def output_pid_path : String
  @state.path("output.pid")
end

private def startup_error_path : String
  @state.path("output.error")
end

private def startup_stage_path : String
  @state.path("output.startup")
end

private def prepare_startup : Nil
  startup_paths = [
    output_pid_path,
    startup_error_path,
    startup_stage_path,
    @state.path("output.transcript.pid"),
    @state.path("output.transcript.error"),
    @state.path("output.transcript.startup"),
    @state.path("output.list.pid"),
    @state.path("output.list.error"),
    @state.path("output.list.startup"),
  ]
  startup_paths.each { |path| File.delete(path) if File.exists?(path) }
  update_startup_stage("connecting to LavinMQ")
end

private def update_startup_stage(stage : String) : Nil
  File.write(startup_stage_path, stage)
end

private def mark_ready : Nil
  File.write(output_pid_path, Process.pid.to_s)
  File.delete(startup_stage_path) if File.exists?(startup_stage_path)
end

private def report_startup_failure(exception : Exception) : Nil
  File.write(startup_error_path, "#{exception.class}: #{exception.message}")
  STDERR.puts "tmux.repl.output: #{exception.class}: #{exception.message}"
end

private def unsubscribe(
  event_queue : AMQP::Client::Queue?,
  consumer_tag : String?
) : Nil
  return unless queue = event_queue
  return unless tag = consumer_tag

  begin
    queue.unsubscribe(tag)
  rescue
  end
end

private def cleanup_readiness : Nil
  File.delete(output_pid_path) if File.exists?(output_pid_path)
  File.delete(startup_stage_path) if File.exists?(startup_stage_path)
end
