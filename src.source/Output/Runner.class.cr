getter session_name : String

@view_mode : Symbol

def initialize(@session_name : String, @view_mode : Symbol = :transcript)
  unless [:transcript, :list].includes?(@view_mode)
    raise ArgumentError.new("Unknown output process view: #{@view_mode}")
  end
  @state = TmuxREPL::State.open(@session_name)
end

include Helpers
include Consume
include Keyboard
include Run
