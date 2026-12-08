require "../../src/output"

describe Output::View do
  it "redraws rows in place without clearing the entire pane" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"echo hello"})))
    output = IO::Memory.new

    view.render(output, height: 8)

    frame = output.to_s
    frame.should_not contain("\e[2J")
    frame.should contain("\e[1;1H")
    frame.should contain("\e[8;1H")
    frame.should contain("\e[0K")
    frame.scan(/\e\[(\d+);1H/).map(&.[1]).should eq((1..8).map(&.to_s))
  end

  it "shows an empty view before any input is submitted" do
    view = Output::View.new
    output = IO::Memory.new

    view.render(output)

    output.to_s.should contain("No inputs yet.")
  end

  it "reports zero output lines without counting the running placeholder" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"wait for output"})))

    streaming = IO::Memory.new
    view.render(streaming, height: 8)
    streaming.to_s.should contain("(running...)")
    streaming.to_s.should contain("[0 output lines so far]")

    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => ""}.to_json))
    completed = IO::Memory.new
    view.render(completed, height: 8)
    completed.to_s.should contain("[0 output lines]")
    completed.to_s.should_not contain("[0 output lines so far]")
  end

  it "shows the newest input while it is running" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"echo hello"})))
    output = IO::Memory.new

    view.render(output)

    output.to_s.should contain("INPUT #1")
    output.to_s.should contain("echo hello")
    output.to_s.should contain("(running...)")
  end

  it "encloses selected output with full-width horizontal rules" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"echo hello"})))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "first output\nsecond output"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 10, width: 41)

    frame = output.to_s
    frame.scan(/─{40}/).size.should eq(2)
    frame.should contain("first output")
    frame.should contain("second output")
  end

  it "keeps the exit status visible in a narrow output pane" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"printf result"})))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "result"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 8, width: 40)

    output.to_s.should contain("result")
    output.to_s.should contain("[exit status: 0]")
    output.to_s.scan(/─{39}/).size.should eq(2)
  end

  it "streams raw output while running, then switches to clean output" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run task"})))
    raw_transcript = "START_MARK_123\nrun task\ntick\nEND_MARK_123__0__"
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => raw_transcript}.to_json))

    streaming = IO::Memory.new
    view.render(streaming)
    streaming.to_s.should contain("START_MARK_123")
    streaming.to_s.should contain("tick")
    streaming.to_s.should contain("[Output lines 1–4 of 4 so far]")

    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "tick\n"}.to_json))

    stripped = IO::Memory.new
    view.render(stripped)
    stripped.to_s.should contain("tick")
    stripped.to_s.should_not contain("START_MARK_123")
    stripped.to_s.should_not contain("END_MARK_123")
    stripped.to_s.should contain("[exit status: 0]")
    stripped.to_s.should contain("[Output lines 1–1 of 1]")
  end

  it "handles a view-toggle event published by the input pane" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run task"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "START_MARK_1\nclean data\nEND_MARK_1__0__"}.to_json))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "clean data\n"}.to_json))

    stripped = IO::Memory.new
    view.render(stripped)
    stripped.to_s.should contain("clean data")
    stripped.to_s.should_not contain("START_MARK_1")

    view.update(JSON.parse(%({"type":"toggle_view","sequence":0})))
    raw = IO::Memory.new
    view.render(raw)
    raw.to_s.should contain("START_MARK_1")
    raw.to_s.should contain("END_MARK_1")
    raw.to_s.should contain("[Output lines 1–3 of 3]")

    view.update(JSON.parse(%({"type":"toggle_view","sequence":0})))
    stripped_again = IO::Memory.new
    view.render(stripped_again)
    stripped_again.to_s.should contain("clean data")
    stripped_again.to_s.should_not contain("START_MARK_1")
    stripped_again.to_s.should contain("[Output lines 1–1 of 1]")
  end

  it "handles scroll events published by the input pane" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"generate output"})))
    output_lines = (1..10).map { |number| "OUTPUT_LINE_#{number.to_s.rjust(2, '0')}" }.join("\n")
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => output_lines}.to_json))

    initial = IO::Memory.new
    view.render(initial, height: 8)
    initial.to_s.should contain("OUTPUT_LINE_10")
    initial.to_s.should_not contain("OUTPUT_LINE_01")
    initial.to_s.should contain("[Output lines 9–10 of 10]")

    view.update(JSON.parse(%({"type":"scroll","sequence":0,"action":"ScrollPageUp"})))
    earlier = IO::Memory.new
    view.render(earlier, height: 8)
    earlier.to_s.should contain("OUTPUT_LINE_08")
    earlier.to_s.should_not contain("OUTPUT_LINE_10")
    earlier.to_s.should contain("[Output lines 8–9 of 10]")

    view.update(JSON.parse(%({"type":"scroll","sequence":0,"action":"ScrollDown"})))
    later = IO::Memory.new
    view.render(later, height: 8)
    later.to_s.should contain("OUTPUT_LINE_10")
    later.to_s.should contain("[Output lines 9–10 of 10]")
  end

  it "reports when the pane is too short to show any output lines" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"generate output"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "one\ntwo\nthree\nfour"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 1)

    output.to_s.should contain("[0 of 4 output lines visible]")
  end


  it "toggles an overview of all available outputs" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"echo first"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "first result\n"}.to_json))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "first result\n"}.to_json))
    view.update(JSON.parse(%({"type":"input","sequence":2,"command":"echo second"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 2, "chunk" => "second result\n"}.to_json))
    view.update(JSON.parse(%({"type":"toggle_list_view","sequence":0})))

    list = IO::Memory.new
    view.render(list, height: 10)

    list.to_s.should contain("AVAILABLE OUTPUTS (2)")
    list.to_s.should contain("* #2 [RUNNING] 1 lines")
    list.to_s.should contain("echo second → second result")
    list.to_s.should contain("  #1 [EXIT 0] 1 lines")
    list.to_s.should contain("echo first → first result")
    list.to_s.should contain("Ctrl+L: return")

    view.update(JSON.parse(%({"type":"toggle_list_view","sequence":0})))
    selected = IO::Memory.new
    view.render(selected, height: 10)
    selected.to_s.should contain("INPUT #2")
    selected.to_s.should contain("second result")
    selected.to_s.should_not contain("AVAILABLE OUTPUTS")
  end

  it "scrolls the available-outputs list independently from the selected output" do
    view = Output::View.new
    (1..6).each do |sequence|
      view.update(JSON.parse({"type" => "input", "sequence" => sequence, "command" => "command #{sequence}"}.to_json))
      view.update(JSON.parse({"type" => "output", "sequence" => sequence, "chunk" => "result #{sequence}"}.to_json))
      view.update(JSON.parse({"type" => "complete", "sequence" => sequence, "status" => 0, "clean_output" => "result #{sequence}"}.to_json))
    end
    view.update(JSON.parse(%({"type":"toggle_list_view","sequence":0})))

    latest = IO::Memory.new
    view.render(latest, height: 7)
    latest.to_s.should contain("#5")
    latest.to_s.should contain("#6")
    latest.to_s.should_not contain("#1")

    view.update(JSON.parse({"type" => "scroll", "sequence" => 0, "action" => "ScrollPageUp"}.to_json))
    earlier = IO::Memory.new
    view.render(earlier, height: 7)
    earlier.to_s.should contain("#4")
    earlier.to_s.should_not contain("#6")

    view.update(JSON.parse(%({"type":"toggle_list_view","sequence":0})))
    current = IO::Memory.new
    view.render(current, height: 7)
    current.to_s.should contain("INPUT #6")
    current.to_s.should_not contain("AVAILABLE OUTPUTS")
  end

  it "shows the selected input and ignores selection of an unknown input" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"first"})))
    view.update(JSON.parse(%({"type":"input","sequence":2,"command":"second"})))
    view.update(JSON.parse(%({"type":"select","sequence":1})))
    view.update(JSON.parse(%({"type":"select","sequence":99})))
    output = IO::Memory.new

    view.render(output)

    output.to_s.should contain("INPUT #1")
    output.to_s.should contain("first")
    output.to_s.should_not contain("INPUT #2")
  end

  it "scrolls output by line and by page while keeping the header and status visible" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"generate output"})))
    output_lines = (1..10).map { |number| "OUTPUT_LINE_#{number.to_s.rjust(2, '0')}" }.join("\n")
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => output_lines}.to_json))

    initial = IO::Memory.new
    view.render(initial, height: 8)
    initial.to_s.should contain("OUTPUT_LINE_10")
    initial.to_s.should_not contain("OUTPUT_LINE_01")
    initial.to_s.should contain("[Output lines 9–10 of 10]")

    view.scroll(TmuxREPL::Keyboard::Action::ScrollPageUp).should be_true
    earlier = IO::Memory.new
    view.render(earlier, height: 8)
    earlier.to_s.should contain("OUTPUT_LINE_08")
    earlier.to_s.should_not contain("OUTPUT_LINE_10")
    earlier.to_s.should contain("[Output lines 8–9 of 10]")
    earlier.to_s.should contain("INPUT #1")
    earlier.to_s.should contain("[exit status: 0]")

    view.scroll(TmuxREPL::Keyboard::Action::ScrollUp).should be_true
    higher = IO::Memory.new
    view.render(higher, height: 8)
    higher.to_s.should contain("OUTPUT_LINE_07")
    higher.to_s.should contain("[Output lines 7–8 of 10]")

    2.times { view.scroll(TmuxREPL::Keyboard::Action::ScrollPageDown) }
    latest = IO::Memory.new
    view.render(latest, height: 8)
    latest.to_s.should contain("OUTPUT_LINE_10")
    latest.to_s.should contain("[Output lines 9–10 of 10]")
  end
  it "wraps a long logical output line into visual rows without changing its line number" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run task"})))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 9, width: 32)

    output.to_s.should contain("abcdefghijklmnopqrstuvwxyz01234")
    output.to_s.should contain("56789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    output.to_s.should contain("[Output lines 1–1 of 1]")
    view.wrap_lines?.should be_true
  end

  it "wraps ANSI-colored output by visible columns and restores color on continuation rows" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run colors"})))
    colored_output = "\e[1;38;2;255;0;0mABCDEFGHIJ\e[0m"
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => colored_output}.to_json))

    output = IO::Memory.new
    view.render(output, height: 9, width: 7)

    frame = output.to_s
    frame.should contain("\e[1;38;2;255;0;0mABCDEF\e[0m")
    frame.should contain("\e[1;38;2;255;0;0mGHIJ\e[0m")
  end

  it "does not display incomplete ANSI sequences split across streamed chunks" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"stream colors"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "ready \e[38;5;"}.to_json))

    partial = IO::Memory.new
    view.render(partial, height: 9, width: 40)
    partial.to_s.should contain("ready ")
    partial.to_s.should_not contain("\e[38;5;")

    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "196mERROR\e[0m"}.to_json))
    complete = IO::Memory.new
    view.render(complete, height: 9, width: 40)
    complete.to_s.should contain("\e[38;5;196mERROR\e[0m")
  end

  it "interprets carriage-return progress updates instead of displaying escape bytes" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"report"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "Progress 10%\r\e[2KDone"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 9, width: 40)

    output.to_s.should contain("Done")
    output.to_s.should_not contain("Progress 10%")
    output.to_s.should_not contain("\e[2K")
    output.to_s.should contain("[Output lines 1–1 of 1 so far]")
  end

  it "interprets cursor and erase controls split across streamed chunks" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"report"})))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "discarded\e[1;"}.to_json))
    view.update(JSON.parse({"type" => "output", "sequence" => 1, "chunk" => "1H\e[2Kreport"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 9, width: 40)

    output.to_s.should contain("report")
    output.to_s.should_not contain("discarded")
    output.to_s.should_not contain("\e[2K")
  end

  it "wraps wide terminal cells without splitting a character" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run wide"})))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "abcdef界Z"}.to_json))

    output = IO::Memory.new
    view.render(output, height: 9, width: 8)

    output.to_s.should contain("abcdef")
    output.to_s.should contain("界Z")
  end

  it "preserves ANSI styles while horizontally clipping output" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run colors"})))
    colored_output = "\e[31m0123456789ABCDEFGHIJ\e[0m"
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => colored_output}.to_json))
    view.toggle_wrap.should be_false

    initial = IO::Memory.new
    view.render(initial, height: 9, width: 12)
    view.scroll(TmuxREPL::Keyboard::Action::ScrollHorizontalRight).should be_true

    shifted = IO::Memory.new
    view.render(shifted, height: 9, width: 12)
    shifted.to_s.should contain("‹\e[31m123456789\e[0m›")
  end

  it "supports no-wrap horizontal scrolling and jumping to either edge" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run task"})))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"}.to_json))
    view.toggle_wrap.should be_false

    initial = IO::Memory.new
    view.render(initial, height: 9, width: 32)
    initial.to_s.should contain("abcdefghijklmnopqrstuvwxyz0123›")
    initial.to_s.should contain("[Output lines 1–1 of 1]")

    view.scroll(TmuxREPL::Keyboard::Action::ScrollHorizontalRight).should be_true
    shifted = IO::Memory.new
    view.render(shifted, height: 9, width: 32)
    shifted.to_s.should contain("‹bcdefghijklmnopqrstuvwxyz0123›")

    view.scroll(TmuxREPL::Keyboard::Action::ScrollHorizontalEnd).should be_true
    ending = IO::Memory.new
    view.render(ending, height: 9, width: 32)
    ending.to_s.should contain("‹6789ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    view.scroll(TmuxREPL::Keyboard::Action::ScrollHorizontalStart).should be_true
    beginning = IO::Memory.new
    view.render(beginning, height: 9, width: 32)
    beginning.to_s.should contain("abcdefghijklmnopqrstuvwxyz0123›")
  end

  it "returns to wrapped mode and resets the horizontal offset" do
    view = Output::View.new
    view.update(JSON.parse(%({"type":"input","sequence":1,"command":"run task"})))
    view.update(JSON.parse({"type" => "complete", "sequence" => 1, "status" => 0, "clean_output" => "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"}.to_json))
    view.toggle_wrap
    view.scroll(TmuxREPL::Keyboard::Action::ScrollHorizontalEnd)

    view.toggle_wrap.should be_true
    output = IO::Memory.new
    view.render(output, height: 9, width: 32)
    output.to_s.should contain("abcdefghijklmnopqrstuvwxyz01234")
    output.to_s.should contain("56789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
  end

  it "keeps transcript and list processes in fixed independent views" do
    transcript = Output::View.new(:transcript)
    transcript.update(JSON.parse(%({"type":"input","sequence":1,"command":"echo hello"})))
    transcript.update(JSON.parse(%({"type":"toggle_list_view","sequence":0})))

    transcript_output = IO::Memory.new
    transcript.render(transcript_output, height: 8)
    transcript_output.to_s.should contain("INPUT #1")
    transcript_output.to_s.should_not contain("AVAILABLE OUTPUTS")

    list = Output::View.new(:list)
    list.update(JSON.parse(%({"type":"input","sequence":1,"command":"echo hello"})))
    list.update(JSON.parse(%({"type":"toggle_list_view","sequence":0})))

    list_output = IO::Memory.new
    list.render(list_output, height: 8)
    list_output.to_s.should contain("AVAILABLE OUTPUTS (1)")
    list_output.to_s.should_not contain("INPUT #1")
  end


end
