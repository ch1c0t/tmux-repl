private def new_output_terminal(text : String? = nil) : Interms::Terminal
  terminal = Interms::Terminal.new(rows: 24, columns: 80, scrollback: 10_000)
  terminal.feed(text) if text
  terminal
end

private def raw_terminal(sequence : UInt64) : Interms::Terminal
  @raw_terminals[sequence] ||= new_output_terminal
end

private def displayed_terminal_for(sequence : UInt64, completed : Bool) : Interms::Terminal?
  clean = @clean_terminals[sequence]?
  show_raw = !completed || @raw_view || clean.nil?
  show_raw ? @raw_terminals[sequence]? : clean
end
