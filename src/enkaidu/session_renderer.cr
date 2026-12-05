require "./prompts/*"
require "./render_event"

module Enkaidu
  # SessionRenderer defines the interface for rendering session output and
  # user prompts within the Enkaidu application. These are callbacks from the app session
  # so that we can implement different rendering systems.
  abstract class SessionRenderer
    # Track whether streaming is enabled or not
    property? streaming = true

    # Emit a one-way render event
    abstract def emit(event : RenderEvent)

    struct Permission
      getter? approved : Bool
      getter? remember : Bool

      def initialize(@approved, @remember); end
    end

    struct Banner
      getter? safe : Bool
      getter message : String

      def initialize(@safe, @message); end
    end

    # Prompt the user with an allow once / allow / deny request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    abstract def ask_permission(description,
                                subject : String | Array(String),
                                caution : String? = nil,
                                banner : Banner? = nil) : Permission

    # Prompt the user with a confirmation request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    # @return True to confirm, false otherwise.
    abstract def ask_confirmation?(description, subject : String | Array(String),
                                   banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool

    # Present prompt and ask for inputs if arguments are defined and no values are
    # present in `params`.
    abstract def ask_inputs(prompt : TemplatePrompt | MCPPrompt, params : Hash? = nil) : Hash(String, String)

    # ------- Convenience helper methods that call `#emit`

    # INFO alerting message
    def info_with(message, help = nil, markdown = false)
      emit(InfoEvent.new(message, help.try(&.to_s), markdown))
    end

    # WARN alerting message
    def warning_with(message, help = nil, markdown = false)
      emit(WarningEvent.new(message, help.try(&.to_s), markdown))
    end

    # ERROR alerting message
    def error_with(message, help = nil, markdown = false)
      emit(ErrorEvent.new(message, help.try(&.to_s), markdown))
    end

    # Response to user command
    def respond_with(message, help = nil, markdown = false)
      emit(RespondEvent.new(message, help.try(&.to_s), markdown))
    end

    # Prompt query text
    def user_query_text(query, via_query_queue = false)
      emit(UserQueryTextEvent.new(query, via_query_queue))
    end

    # Prompt query image
    def user_query_image_url(url)
      emit(UserQueryImageUrlEvent.new(url))
    end

    def time_elapsed(duration : Time::Span, label : String? = nil)
      emit(TimeElapsedEvent.new(duration, label))
    end

    def session_reset(old_session : Session, new_session : Session)
      emit(SessionResetEvent.new(old_session, new_session))
    end

    def session_pushed(depth, keep_tools, keep_prompts, keep_history)
      emit(SessionPushedEvent.new(depth, keep_tools, keep_prompts, keep_history))
    end

    def session_popped(depth)
      emit(SessionPoppedEvent.new(depth))
    end

    def session_stack_new(name)
      emit(SessionStackNewEvent.new(name))
    end

    def session_stack_changed(name)
      emit(SessionStackChangedEvent.new(name))
    end

    def llm_tool_call(name, args)
      emit(LlmToolCallEvent.new(name, args))
    end

    def llm_text(text, reasoning : Bool, starting : Bool = false, ending : Bool = false)
      emit(LlmTextEvent.new(text, reasoning, starting, ending))
    end

    def llm_text_block(text, reasoning : Bool)
      emit(LlmTextBlockEvent.new(text, reasoning))
    end

    def llm_image_url(url)
      emit(LlmImageUrlEvent.new(url))
    end

    def llm_error(err, message : String? = nil)
      emit(LlmErrorEvent.new(err, message))
    end

    def mcp_initialized(uri)
      emit(McpInitializedEvent.new(uri))
    end

    def mcp_tools_found(count)
      emit(McpToolsFoundEvent.new(count))
    end

    def mcp_tool_ready(function)
      emit(McpToolReadyEvent.new(function))
    end

    def mcp_prompts_found(count)
      emit(McpPromptsFoundEvent.new(count))
    end

    def mcp_prompt_ready(prompt)
      emit(McpPromptReadyEvent.new(prompt))
    end

    def mcp_calling_tool(uri, name, args)
      emit(McpCallingToolEvent.new(uri, name, args))
    end

    def mcp_calling_tool_result(uri, name, result)
      emit(McpCallingToolResultEvent.new(uri, name, result))
    end

    def mcp_error(ex)
      emit(McpErrorEvent.new(ex))
    end
  end
end
