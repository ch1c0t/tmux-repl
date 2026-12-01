# Assemble the four visible components for one selected input.
private def render_selected(
  io : IO,
  sequence : UInt64,
  command : String,
  screen_height : Int32,
  screen_width : Int32
) : Nil
  completed = @statuses.has_key?(sequence)
  displayed_output, mode_label = displayed_output_for(sequence, completed)
  terminal = displayed_terminal_for(sequence, completed)
  snapshot = terminal.try(&.snapshot)

  header = header_lines(sequence, command, mode_label, screen_width)
  footer = footer_lines(sequence, screen_width)

  header, footer, body_height = fit_sections(header, footer, screen_height)
  viewport = build_viewport(snapshot, displayed_output, completed, body_height, screen_width)
  footer[-1] = viewport.line_summary(completed)

  write_frame(io, compose_frame(header, viewport, footer), screen_height, screen_width)
end

# Choose the original transcript for RAW/copy and the extracted output for STRIPPED.
private def displayed_output_for(sequence : UInt64, completed : Bool) : Tuple(String?, String)
  clean_output = @clean_outputs[sequence]?
  show_raw = !completed || @raw_view || clean_output.nil?
  mode_label = completed ? (show_raw ? "RAW" : "STRIPPED") : "STREAMING"
  {show_raw ? @outputs[sequence]? : clean_output, mode_label}
end

private def header_lines(sequence : UInt64, command : String, mode_label : String, width : Int32) : Array(String)
  wrap_label = @wrap_lines ? "WRAP" : "NO-WRAP"
  ["INPUT ##{sequence} [#{mode_label}; #{wrap_label}]", *output_lines(command), "─" * width]
end

private def footer_lines(sequence : UInt64, width : Int32) : Array(String)
  controls = if @wrap_lines
    "[WRAP · Up/Down: scroll · Ctrl+W: no-wrap · Ctrl+L: list]"
  else
    "[NO-WRAP · ←/→: horizontal · Home/End: edges · Ctrl+W: wrap]"
  end
  controls = "[exit status: #{@statuses[sequence]}] · #{controls}" if @statuses.has_key?(sequence)
  ["─" * width, controls, ""]
end

private def fit_sections(header : Array(String), footer : Array(String), height : Int32) : Tuple(Array(String), Array(String), Int32)
  footer = footer.last(height)
  header_limit = {height - footer.size - 1, 0}.max
  header = header.first(header_limit) if header.size > header_limit
  {header, footer, height - header.size - footer.size}
end

private def build_viewport(
  snapshot : IntermsTerminal::Terminal::Snapshot?,
  displayed_output : String?,
  completed : Bool,
  height : Int32,
  width : Int32
) : Viewport
  lines = snapshot.try(&.lines) || [] of IntermsTerminal::Terminal::Line
  placeholder = lines.empty? && displayed_output.nil? && !completed
  if @wrap_lines
    @horizontal_offset = 0
  else
    widest = lines.max_of?(&.width) || 0
    maximum = {widest - (width - 1), 0}.max
    @horizontal_offset = maximum if @horizontal_offset > maximum
  end

  rows = viewport_rows(lines, width)
  rows << {"(running...)", 0} if placeholder
  @body_height = height
  @scrollable_lines = rows.size

  max_offset = {@scrollable_lines - @body_height, 0}.max
  @scroll_offset = @scroll_offset.clamp(0, max_offset)
  visible_end = @scrollable_lines - @scroll_offset
  visible_start = {visible_end - @body_height, 0}.max
  visible_count = visible_end - visible_start
  visible_lines = [] of String
  first_line : Int32? = nil
  last_line : Int32? = nil

  visible_count.times do |index|
    row = rows[visible_start + index]
    visible_lines << row[0]
    logical_line = row[1] + 1
    first_line ||= logical_line
    last_line = logical_line
  end
  Viewport.new(visible_lines, lines.size, first_line, last_line)
end

private def viewport_rows(
  lines : Array(IntermsTerminal::Terminal::Line),
  width : Int32
) : Array(Tuple(String, Int32))
  rows = [] of Tuple(String, Int32)
  lines.each_with_index do |line, index|
    rendered = @wrap_lines ? wrap_terminal_line(line, width) : [horizontal_terminal_line(line, width)]
    rendered.each { |row| rows << {row, index} }
  end
  rows
end

private def viewport_row_count(lines : Array(IntermsTerminal::Terminal::Line), width : Int32) : Int32
  viewport_rows(lines, width).size
end

private def wrap_terminal_line(line : IntermsTerminal::Terminal::Line, width : Int32) : Array(String)
  width = 1 if width < 1
  return [""] if line.width == 0

  rows = [] of String
  offset = 0
  while offset < line.width
    rows << line.render(offset, width)
    offset += width
  end
  rows
end

private def horizontal_terminal_line(line : IntermsTerminal::Terminal::Line, width : Int32) : String
  left_marker = @horizontal_offset > 0
  content_width = {width - (left_marker ? 1 : 0), 0}.max
  right_marker = line.width - @horizontal_offset > content_width
  content_width -= 1 if right_marker && content_width > 0
  content = line.render(@horizontal_offset, content_width)
  String.build do |io|
    io << "‹" if left_marker
    io << content
    io << "›" if right_marker
  end
end

private def display_width(text : String) : Int32
  IntermsTerminal::Terminal::Line.from_text(strip_sgr(text)).width
end

private def strip_sgr(text : String) : String
  text.gsub(/\e\[[0-9;]*m/, "")
end

private def slice_display_columns(text : String, start_column : Int32, width : Int32) : String
  IntermsTerminal::Terminal::Line.from_text(text).render(start_column, width)
end

private def compose_frame(header : Array(String), viewport : Viewport, footer : Array(String)) : Array(String)
  frame = header.dup
  frame.concat(viewport.lines)
  frame.concat(footer)
  frame
end

private def write_frame(io : IO, lines : Array(String), height : Int32, width : Int32) : Nil
  output = String.build do |buffer|
    height.times do |index|
      line = lines[index]? || ""
      buffer << "\e[" << (index + 1) << ";1H"
      buffer << fit_frame_line(line, width)
      buffer << "\e[0K"
    end
  end
  io.print output
  io.flush
end

private def fit_frame_line(line : String, width : Int32) : String
  return "" if width <= 0
  return line if display_width(line) <= width
  slice_display_columns(line, 0, width - 1) + "…"
end

private def render_output_list(io : IO, height : Int32, width : Int32) : Nil
  sequences = @inputs.keys.sort
  if sequences.empty?
    write_frame(io, ["AVAILABLE OUTPUTS (0)", "No outputs have been submitted.", "[Ctrl+L: return]"], height, width)
    return
  end
  header = [
    "AVAILABLE OUTPUTS (#{sequences.size})",
    "[Up/Down: scroll · PageUp/PageDown: page · Ctrl+L: return]",
    "─" * 40,
  ]
  footer = ["* = currently displayed output", ""].last(height)
  header_limit = {height - footer.size - 1, 0}.max
  header = header.first(header_limit) if header.size > header_limit
  @list_body_height = height - header.size - footer.size
  @list_scrollable_lines = sequences.size

  max_offset = {@list_scrollable_lines - @list_body_height, 0}.max
  @list_scroll_offset = @list_scroll_offset.clamp(0, max_offset)
  visible_end = @list_scrollable_lines - @list_scroll_offset
  visible_start = {visible_end - @list_body_height, 0}.max
  visible_count = visible_end - visible_start
  rows = Array(String).new(visible_count)
  visible_count.times { |index| rows << output_list_line(sequences[visible_start + index], width) }
  footer[-1] = visible_count == 0 ? "[0 of #{sequences.size} outputs visible]" : "[Outputs #{visible_start + 1}–#{visible_end} of #{sequences.size}]"

  frame = header.dup
  frame.concat(rows)
  frame.concat(footer)
  write_frame(io, frame, height, width)
end

private def output_list_line(sequence : UInt64, width : Int32) : String
  marker = sequence == @selected_sequence ? "*" : " "
  status = if exit_status = @statuses[sequence]?
    "EXIT #{exit_status}"
  else
    "RUNNING"
  end
  terminal = displayed_terminal_for(sequence, @statuses.has_key?(sequence))
  visible_lines = terminal.try(&.snapshot.lines) || [] of IntermsTerminal::Terminal::Line
  preview = visible_lines.first?.try(&.text) || "(no output yet)"
  command = @inputs[sequence].gsub(/[\r\n\t ]+/, " ").strip
  line = "#{marker} ##{sequence} [#{status}] #{visible_lines.size} lines | #{command} → #{preview}"
  truncate_list_line(line, width)
end

private def truncate_list_line(line : String, width : Int32) : String
  return "" if width <= 0
  return line if display_width(line) <= width
  return slice_display_columns(line, 0, width) if width == 1
  slice_display_columns(line, 0, width - 1) + "…"
end

private def usable_width(width : Int32) : Int32
  width = width - 1
  width > 0 ? width : 1
end

private def terminal_width : Int32
  width = Tmux::Pane.from_env.width
  width > 0 ? width : 80
rescue
  ENV["COLUMNS"]?.try(&.to_i?) || 80
end
