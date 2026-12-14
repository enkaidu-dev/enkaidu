require "../session_renderer"
require "./work"
require "./render_events/*"

require "reply"

module Enkaidu::WUI
  alias ConfirmationChannel = Channel(Bool)
  alias PermissionChannel = Channel(SessionRenderer::Permission)
  alias InputsChannel = Channel(Hash(String, String))

  # This class is responsible for rendering console outputs into a queue
  # for retrieval by API
  class EventRenderer < SessionRenderer
    private getter queue = Deque(Render::Event).new

    # Confirmation requests made to the WUI
    private getter pending_confirmations = Hash(String, ConfirmationChannel).new

    # Permission requests made to the WUI
    private getter pending_permissions = Hash(String, PermissionChannel).new

    # Input requests made to the WUI
    private getter pending_inputs = Hash(String, InputsChannel).new

    private getter work_channel : Channel(Work)

    def initialize(@work_channel); end

    private def post_event(event)
      queue_size_before_post = queue.size
      queue.push(event)
      # Only signal channel if first event
      work_channel.send(Work::RenderEventPosted) if queue_size_before_post.zero?
    end

    def event?
      queue.shift?
    end

    # ameba:disable Metrics/CyclomaticComplexity
    def emit(event : RenderEvent)
      case event
      when InfoEvent                 then render_info_with(event.message, event.help, event.markdown?)
      when WarningEvent              then render_warning_with(event.message, event.help, event.markdown?)
      when ErrorEvent                then render_error_with(event.message, event.help, event.markdown?)
      when RespondEvent              then render_respond_with(event.message, event.help, event.markdown?)
      when UserQueryTextEvent        then render_user_query_text(event.query, event.via_query_queue?)
      when UserQueryImageUrlEvent    then render_user_query_image_url(event.url)
      when TimeElapsedEvent          then render_time_elapsed(event.duration, event.label)
      when SessionResetEvent         then render_session_reset(event.old_session, event.new_session)
      when SessionPushedEvent        then render_session_pushed(event.depth, event.keep_tools?, event.keep_prompts?, event.keep_history?)
      when SessionPoppedEvent        then render_session_popped(event.depth)
      when SessionStackNewEvent      then render_session_stack_new(event.name)
      when SessionStackChangedEvent  then render_session_stack_changed(event.name)
      when LlmToolCallEvent          then render_llm_tool_call(event.name, event.args)
      when LlmTextEvent              then render_llm_text(event.text, event.reasoning?, event.starting?, event.ending?)
      when LlmTextBlockEvent         then render_llm_text_block(event.text, event.reasoning?)
      when LlmImageUrlEvent          then render_llm_image_url(event.url)
      when LlmErrorEvent             then render_llm_error(event.err, event.message)
      when McpInitializedEvent       then render_mcp_initialized(event.uri)
      when McpToolsFoundEvent        then render_mcp_tools_found(event.count)
      when McpToolReadyEvent         then render_mcp_tool_ready(event.function)
      when McpPromptsFoundEvent      then render_mcp_prompts_found(event.count)
      when McpPromptReadyEvent       then render_mcp_prompt_ready(event.prompt)
      when McpCallingToolEvent       then render_mcp_calling_tool(event.uri, event.name, event.args)
      when McpCallingToolResultEvent then render_mcp_calling_tool_result(event.uri, event.name, event.result)
      when McpErrorEvent             then render_mcp_error(event.ex)
      else
        raise "Unhandled RenderEvent: #{event.class}"
      end
    end

    # delegate to `#render_info_with`
    private def render_respond_with(message, help = nil, markdown = false)
      if help && !(body = help.to_s).empty?
        post_event Render::HelpResponse.new(message, body)
      else
        render_info_with message, help, markdown
      end
    end

    private def render_info_with(message, help = nil, markdown = false)
      post_event Render::InfoMessage.new(message, details: help.to_s, markdown: markdown)
    end

    private def render_warning_with(message, help = nil, markdown = false)
      post_event Render::WarningMessage.new(message, details: help.to_s, markdown: markdown)
    end

    private def render_error_with(message, help = nil, markdown = false)
      post_event Render::ErrorMessage.new(message, details: help.to_s, markdown: markdown)
    end

    private def render_time_elapsed(duration : Time::Span, label : String? = nil)
      elapsed = duration.total_seconds.format(decimal_places: 3, only_significant: true)
      render_info_with("#{label}#{elapsed}s elapsed.")
    end

    private def render_user_query_text(query, via_query_queue = false)
      post_event Render::Query.new(Render::ContentType::Text, query, via_query_queue)
    end

    private def render_user_query_image_url(url)
      post_event Render::Query.new(Render::ContentType::ImageUrl, url)
    end

    # Prompt the user with an allow once / allow / deny request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    def ask_permission(description,
                       subject : String | Array(String),
                       caution : String? = nil,
                       banner : Banner? = nil) : Permission
      permission_id = Random::Secure.hex(16)
      permission_channel = Channel(Permission).new
      pending_permissions[permission_id] = permission_channel

      post_event Render::SecurityPermission.new(description, subject, permission_id, banner)

      # Wait for the response
      result = permission_channel.receive
      pending_permissions.delete(permission_id)
      result
    end

    # Prompt the user with a confirmation request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    # @return True to confirm, false otherwise.
    def ask_confirmation?(description, subject : String | Array(String),
                          banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
      confirmation_id = Random::Secure.hex(16)
      confirmation_channel = Channel(Bool).new
      pending_confirmations[confirmation_id] = confirmation_channel

      post_event Render::SecurityConfirmation.new(description, subject, confirmation_id, banner)

      # Wait for the response
      result = confirmation_channel.receive
      pending_confirmations.delete(confirmation_id)
      result
    end

    private def render_session_reset(old_session : Session, new_session : Session)
      post_event Render::SessionReset.new
      post_event Render::SessionInfo.new(new_session)
    end

    # The runtime is done (e.g. /bye) and the server is shutting down: post the
    # one-shot "session is over" signal the web UI uses to lock its prompt bar.
    def session_shutdown
      post_event Render::SessionShutdown.new
    end

    private def render_session_pushed(depth, keep_tools, keep_prompts, keep_history)
      post_event Render::SuccessMessage.new("SESSION PUSHED (#{depth}) #{keep_history ? "with" : "without"} session history")
    end

    private def render_session_popped(depth)
      post_event Render::SuccessMessage.new("SESSION POPPED (#{depth})")
    end

    private def render_session_stack_new(name)
      # IMPROVE this later
      render_session_stack_changed(name)
    end

    private def render_session_stack_changed(name)
      post_event Render::SuccessMessage.new("SESSION STACK CHANGED (#{name})")
    end

    # Server handler calls to provide response to a pending confirmation request
    def respond_to_confirmation(confirmation_id : String, approved : Bool)
      if channel = pending_confirmations[confirmation_id]?
        channel.send(approved)
      end
    end

    # Server handler calls to provide response to a pending permission request
    def respond_to_permission(permission_id : String, approved : Bool, remember : Bool)
      if channel = pending_permissions[permission_id]?
        channel.send(Permission.new(approved, remember))
      end
    end

    LLM_MAX_TOOL_CALL_ARGS_LENGTH = 72

    private def render_llm_tool_call(name, args)
      post_event Render::LLMToolCall.new(name, args.to_s)
    end

    private def render_llm_error(err, message : String? = nil)
      if message
        render_warning_with("#{message}")
      else
        render_warning_with("#{err.to_json}")
      end
    end

    private def render_llm_text(text, reasoning : Bool, starting : Bool = false, ending : Bool = false)
      if streaming?
        post_event Render::LLMTextFragment.new(text, reasoning: reasoning)
      else
        render_llm_text_block(text, reasoning: reasoning)
      end
    end

    private def render_llm_text_block(text, reasoning : Bool)
      post_event Render::LLMText.new(text, reasoning: reasoning)
    end

    private def render_llm_image_url(url)
      post_event Render::LLMImageUrl.new(url)
    end

    private def render_mcp_initialized(uri)
      post_event Render::SuccessMessage.new("MCP connection: #{uri}")
    end

    private def render_mcp_tools_found(count)
      post_event Render::SuccessMessage.new("MCP found #{count} tools")
    end

    private def render_mcp_tool_ready(function)
      name = function.is_a?(String) ? function : function.name
      post_event Render::SuccessMessage.new("MCP added function: #{name}")
    end

    private def render_mcp_prompts_found(count)
      post_event Render::SuccessMessage.new("MCP found #{count} prompts")
    end

    private def render_mcp_prompt_ready(prompt)
      name = prompt.is_a?(String) ? prompt : prompt.name
      post_event Render::SuccessMessage.new("MCP found prompt: #{name}")
    end

    def ask_inputs(prompt : TemplatePrompt | MCPPrompt, params : Hash? = nil) : Hash(String, String)
      return {} of String => String unless (args = prompt.arguments) && args.size.positive?

      input_id = Random::Secure.hex(16)
      input_channel = InputsChannel.new
      pending_inputs[input_id] = input_channel

      case prompt
      when MCPPrompt
        post_event Render::AskForInputs.new(input_id, prompt)

        # Wait for the response
        result = input_channel.receive
        pending_inputs.delete(input_id)
        result
      when TemplatePrompt
        # Extract argu values if any match
        pre_filled = {} of String => String
        prompt.arguments.each do |arg|
          if value = params.try(&.[arg.name]?)
            pre_filled[arg.name] = value.to_s
          end
        end
        if pre_filled.size < prompt.arguments.size
          # Not all arguments pre-filled
          post_event Render::AskForInputs.new(input_id, prompt, pre_filled)

          # Wait for the response
          result = input_channel.receive
          pending_inputs.delete(input_id)
          result
        else
          # Return all the pre-filled, don't prompt user
          pre_filled
        end
      else
        {} of String => String
      end
    end

    # Server handler calls to provide response to a pending confirmation request
    def respond_to_input(input_id : String, inputs : Hash(String, String))
      if channel = pending_inputs[input_id]?
        channel.send(inputs)
      end
    end

    MCP_MAX_TOOL_CALL_ARGS_LENGTH = 72

    private def render_mcp_calling_tool(uri, name, args)
      post_event Render::SuccessMessage.new(
        "MCP calling \"#{name}\" (at #{uri}) with:",
        details: "`#{args}`", markdown: true)
    end

    MCP_MAX_TOOL_RESULT_LENGTH = 72

    private def render_mcp_calling_tool_result(uri, name, result)
      post_event Render::SuccessMessage.new(
        "MCP call \"#{name}\" RESULT:",
        details: "`#{result}`", markdown: true)
    end

    private def render_mcp_error(ex)
      details = case ex
                when MCPC::ResponseError
                  JSON.build(indent: 2) { |builder| ex.details.to_json(builder) }
                when MCPC::ResultError
                  JSON.build(indent: 2) { |builder| ex.data.to_json(builder) }
                else
                  ex.inspect_with_backtrace
                end
      post_event Render::ErrorMessage.new(
        "MCP error: #{ex.class}: #{ex}",
        details: "```\n#{details}\n```", markdown: true)
    end

    private def trim_text(text, max_length)
      suffix = ""
      str = text
      if str.size > max_length
        str = str[..max_length]
        suffix = "... >8"
      end
      "#{str}#{suffix.colorize.mode(:bold)}"
    end
  end
end
