require "./session_renderer"

module Enkaidu
  # A SessionRenderer wrapper for forked/sub-agent sessions that decouples
  # sub-agent output from the parent renderer.
  #
  # One-way `RenderEvent`s are handled according to `mode`:
  # - `Passthrough`: forwards events to `parent`
  # - `Suppress`: drops events
  # - `Capture`: buffers events in `captured_events` for later inspection or replay
  #
  # Interactive prompts (`ask_permission`, `ask_confirmation?`, `ask_inputs`)
  # always delegate to `parent`, serialized through `prompt_mutex` so concurrent
  # sub-agents never interleave user prompts.
  class ScopedRenderer < SessionRenderer
    enum Mode
      Passthrough
      Suppress
      Capture
    end

    getter parent : SessionRenderer
    property mode : Mode
    getter captured_events : Array(RenderEvent)
    getter prompt_mutex : Mutex

    def initialize(@parent : SessionRenderer,
                   @mode : Mode = Mode::Passthrough,
                   @prompt_mutex : Mutex = Mutex.new)
      @captured_events = [] of RenderEvent
    end

    def emit(event : RenderEvent)
      case @mode
      when .passthrough?
        @parent.emit(event)
      when .capture?
        @captured_events << event
      when .suppress?
        # Intentionally dropped
      end
    end

    def replay(target : SessionRenderer = @parent) : Nil
      @captured_events.each { |event| target.emit(event) }
    end

    def clear_captured : Nil
      @captured_events.clear
    end

    def ask_permission(description,
                       subject : String | Array(String),
                       caution : String? = nil,
                       banner : Banner? = nil) : Permission
      @prompt_mutex.synchronize do
        @parent.ask_permission(description, subject, caution: caution, banner: banner)
      end
    end

    def ask_confirmation?(description, subject : String | Array(String),
                          banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
      @prompt_mutex.synchronize do
        @parent.ask_confirmation?(description, subject, banner: banner)
      end
    end

    def ask_inputs(prompt : TemplatePrompt | MCPPrompt, params : Hash? = nil) : Hash(String, String)
      @prompt_mutex.synchronize do
        @parent.ask_inputs(prompt, params)
      end
    end
  end
end
