private def handle_message(
  message : AMQP::Client::DeliverMessage,
  view : View
) : Nil
  begin
    data = JSON.parse(message.body_io.to_s)
    sequence = data["sequence"].as_i64.to_u64
    event_type = data["type"].as_s
    event_received_at = Time.instant if TmuxREPL.trace_timing_enabled?

    case event_type
    when "toggle_output_zoom", "toggle_list_view"
      # These actions belong to the parent Interms manager.
    when "yank_output"
      yank_output(view) if @view_mode == :transcript
    else
      view.update(data)

      render_started_at = Time.instant if TmuxREPL.trace_timing_enabled?
      view.render
      if render_started = render_started_at
        TmuxREPL.trace_timing(
          @session_name, "output.#{@view_mode}", "event_rendered", render_started,
          "type=#{event_type} sequence=#{sequence}"
        )
      end
    end
    if event_started = event_received_at
      TmuxREPL.trace_timing(
        @session_name, "output.#{@view_mode}", "event_handled", event_started,
        "type=#{event_type} sequence=#{sequence}"
      )
    end
    message.ack
  rescue ex
    STDERR.puts "tmux.repl.output.#{@view_mode}: invalid event: #{ex.message}"
    begin
      message.reject(requeue: false)
    rescue
    end
  end
end

# Copy the complete selected output to both X11 selections.
private def yank_output(view : View) : Nil
  unless output = view.current_output
    return
  end

  X11Clipboard.new.copy(output)
  DesktopNotification.new.output_copied
  nil
rescue ex
  record_yank_failure(ex)
end

# Keep yank failures out of the rendered terminal pane.
private def record_yank_failure(exception : Exception) : Nil
  File.open(File.join(state_dir, "output.yank.log"), "a") do |file|
    file.puts("#{Time.utc}: #{exception.class}: #{exception.message}")
  end
rescue
end
