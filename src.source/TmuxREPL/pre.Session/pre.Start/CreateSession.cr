private def create_session(server : Tmux::Server, focus : Bool) : Nil
  dir = state_dir
  session : Tmux::Session? = nil
  worker_process : Process? = nil

  begin
    @state.prepare
    if !@command && !@custom_command_mode
      File.write(File.join(dir, "input.startup"), "launching #{resolved_input_executable}")
    end

    created = if @command
      File.write(File.join(dir, "output.log"), "")
      server.new_session(
        name: @name,
        detached: true,
        start_directory: @start_directory,
        environment: session_environment
      )
    else
      server.new_session(
        name: @name,
        detached: true,
        start_directory: @start_directory,
        command: [resolved_input_executable, "--input", @name],
        environment: amqp_environment
      )
    end
    session = created

    if !@command && !@custom_command_mode
      wait_for_ready(File.join(dir, "input.pid"), resolved_input_executable)
      File.write(File.join(dir, "worker.startup"), "launching #{resolved_worker_executable}")
      worker_environment = {} of String => String?
      ENV.each { |key, value| worker_environment[key] = value }
      session_environment.each { |key, value| worker_environment[key] = value }

      worker_process = Process.new(
        resolved_worker_executable,
        ["--worker", @name, created.session_id],
        env: worker_environment,
        input: Process::Redirect::Close,
        output: Process::Redirect::Close,
        error: Process::Redirect::Close
      )
      wait_for_ready(File.join(dir, "worker.pid"), resolved_worker_executable)
    elsif @custom_command_mode
      wait_for_ready(File.join(dir, "input.pid"), resolved_input_executable)
    end

    configure_session(created)

    unless @command
      wait_for_ready(File.join(dir, "output.pid"), resolved_output_executable)
    end

    activate(created) if focus
  rescue ex
    if process = worker_process
      begin
        Process.signal(Signal::TERM, process.pid)
        process.wait
      rescue
      end
    end
    cleanup_failed_start(server, session, dir)
    STDERR.puts "tmux.repl: #{ex.message}"
    raise ex
  end
end

private def wait_for_ready(path : String, process_name : String) : Nil
  error_path = path.sub(/\.pid$/, ".error")
  stage_path = path.sub(/\.pid$/, ".startup")
  deadline = Time.instant + 5.seconds

  while Time.instant < deadline
    if File.exists?(error_path)
      details = File.read(error_path).strip
      raise "#{process_name} failed before readiness: #{details}"
    end

    return if File.exists?(path)
    sleep 10.milliseconds
  end

  if File.exists?(error_path)
    details = File.read(error_path).strip
    raise "#{process_name} failed before readiness: #{details}"
  end

  stage = File.read(stage_path).strip if File.exists?(stage_path)
  detail = stage ? " while #{stage}" : ""
  raise "Timed out waiting for #{process_name} readiness at #{path}#{detail}"
end

private def configure_session(session : Tmux::Session) : Nil
  window = session.active_window
  input_pane = window.active_pane

  if @command
    log = File.join(state_dir, "output.log")
    input_pane.run!("pipe-pane", "-o", "-t", input_pane.pane_id, "cat >> #{shell_quote(log)}")
    input_pane.split(
      :right,
      detached: true,
      command: [resolved_output_executable, "--log", log]
    )
    input_pane.send_keys(input_command, literal: true)
  else
    File.write(File.join(state_dir, "output.startup"), "launching #{resolved_output_executable}") unless @custom_command_mode

    output_command = [resolved_output_executable, @name]
    if TmuxREPL.trace_timing_enabled?
      trace_path = ENV["TMUX_REPL_TRACE_FILE"]? || @state.log_path("timing.log")
      output_command = [
        "env",
        "TMUX_REPL_TRACE_TIMING=1",
        "TMUX_REPL_TRACE_FILE=#{trace_path}",
        "TMUX_REPL_SESSION_STATE=#{@state.base_path}",
        *output_command,
      ]
    end

    input_pane.split(
      :right,
      detached: true,
      command: output_command
    )
    input_pane.select
  end

  window.select_layout("even-horizontal")
  input_pane.select
end

private def input_command : String
  @command.not_nil!.map { |argument| shell_quote(argument) }.join(" ")
end

private def cleanup_failed_start(server : Tmux::Server, session : Tmux::Session?, dir : String) : Nil
  begin
    if active_session = session
      active_session.kill
    else
      server.cmd("kill-session", "-t", @name)
    end
  rescue Tmux::Error
  end
  @state.cleanup_runtime
end
