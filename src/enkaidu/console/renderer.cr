require "colorize"
require "termify"

require "./style_sheet"
require "./input_reader"

require "../session_renderer"

module Enkaidu::Console
  # This class is responsible for rendering console outputs.
  class Renderer < SessionRenderer
    include StyleApplicator
    include Markdown

    private getter progress : Progress = Progress.new("Engaging")

    private def prompter
      @prompter ||= Prompter.new(self)
    end

    def ask_permission(description,
                       subject : String | Array(String),
                       caution : String? = nil,
                       banner : Banner? = nil) : Permission
      prompter.ask_permission(description, subject, caution, banner)
    end

    def ask_confirmation?(description, subject : String | Array(String),
                          banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
      prompter.ask_confirmation?(description, subject, banner)
    end

    def ask_inputs(prompt : TemplatePrompt | MCPPrompt, params : Hash? = nil) : Hash(String, String)
      prompter.ask_inputs(prompt, params)
    end

    protected getter term_scroll_region = Termify::ScrollRegion.new(Termify.terminal, 5)

    # Call when exiting Enkaidu, especially on interrupts, to clean
    # up interim terminal state
    def reset
      term_scroll_region.stop if term_scroll_region.active?
    end

    # ameba:disable Metrics/CyclomaticComplexity
    def emit(event : RenderEvent)
      case event
      when InfoEvent                 then render_info_with(event.message, event.help, event.markdown?)
      when WarningEvent              then render_alert(:warning_tag, :warning, "WARN", event.message, event.help, event.markdown?)
      when ErrorEvent                then render_alert(:error_tag, :error, "ERROR", event.message, event.help, event.markdown?)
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
      when McpToolsFoundEvent        then render_mcp_items_found("tools", event.count)
      when McpToolReadyEvent         then render_mcp_item_ready("function", event.function)
      when McpPromptsFoundEvent      then render_mcp_items_found("prompts", event.count)
      when McpPromptReadyEvent       then render_mcp_item_ready("prompt", event.prompt)
      when McpCallingToolEvent       then render_mcp_calling_tool(event.uri, event.name, event.args)
      when McpCallingToolResultEvent then render_mcp_calling_tool_result(event.uri, event.name, event.result)
      when McpErrorEvent             then render_mcp_error(event.ex)
      else                                raise "Unhandled render event: #{event.class}"
      end
    end

    private def err_puts_text(help, markdown)
      text = prepare_text(help, markdown)
      STDERR.puts unless text.to_s.starts_with? '\n'
      STDERR.puts text
    end

    private def render_respond_with(message, help = nil, markdown = false)
      puts fmt(:response, message)
      return unless help
      puts prepare_text(help, markdown)
    end

    protected def render_info_with(message, help = nil, markdown = false)
      render_alert(:info_tag, :info, "INFO", message, help, markdown)
    end

    private def render_alert(tag_style : Symbol, msg_style : Symbol, label : String, message : String, help : String?, markdown : Bool)
      STDERR.print fmt(tag_style, label), " "
      STDERR.puts fmt(msg_style, message)
      return unless help
      err_puts_text help, markdown
    end

    private def render_time_elapsed(duration : Time::Span, label : String? = nil)
      puts if streaming?
      elapsed = duration.total_seconds.format(decimal_places: 3, only_significant: true)
      puts fmt(:after_reply, "#{label}#{elapsed}s elapsed.")
    end

    private def render_user_query_text(query, via_query_queue = false)
      cat = via_query_queue ? :query_prefix_by_queue : :query_prefix_by_user
      prefix0 = fmt(cat, "QUERY > ")
      prefix1 = fmt(cat, "      > ")
      query_lines = query.split('\n')
      query_lines.each_with_index do |line, index|
        print index.zero? ? prefix0 : prefix1
        puts line
      end
    end

    private RESET = <<-ANSI
      ░░░░░░  ░░░░░░░ ░░░░░░░ ░░░░░░░ ░░░░░░░░
      ▒▒   ▒▒ ▒▒      ▒▒      ▒▒         ▒▒
      ▒▒▒▒▒▒  ▒▒▒▒▒   ▒▒▒▒▒▒▒ ▒▒▒▒▒      ▒▒
      ▓▓   ▓▓ ▓▓           ▓▓ ▓▓         ▓▓
      ██   ██ ███████ ███████ ███████    ██
      ANSI

    private SWITCHED = <<-ANSI
      ░░░░░░░ ░░     ░░ ░░ ░░░░░░░░  ░░░░░░ ░░   ░░ ░░░░░░░ ░░░░░░
      ▒▒      ▒▒     ▒▒ ▒▒    ▒▒    ▒▒      ▒▒   ▒▒ ▒▒      ▒▒   ▒▒
      ▒▒▒▒▒▒▒ ▒▒  ▒  ▒▒ ▒▒    ▒▒    ▒▒      ▒▒▒▒▒▒▒ ▒▒▒▒▒   ▒▒   ▒▒
           ▓▓ ▓▓ ▓▓▓ ▓▓ ▓▓    ▓▓    ▓▓      ▓▓   ▓▓ ▓▓      ▓▓   ▓▓
      ███████  ███ ███  ██    ██     ██████ ██   ██ ███████ ██████
      ANSI

    private def render_session_reset(old_session : Session, new_session : Session)
      puts fmt(:session_banner, RESET)
    end

    private def render_session_pushed(depth, keep_tools, keep_prompts, keep_history)
      puts fmt(:session_open, "┌─── SESSION PUSHED (#{depth}) ─────────────────────#{keep_history ? "─────" : "─ No history ─────"}")
    end

    private def render_session_popped(depth)
      puts fmt(:session_close, "└───────────────────────────────────────────────────────────")
    end

    private def render_session_stack_new(name)
      # IMPROVE this later
      render_session_stack_changed(name)
    end

    private def render_session_stack_changed(name)
      puts
      puts fmt(:session_banner, SWITCHED)
    end

    private def render_user_query_image_url(url)
      print fmt(:query_prefix_by_user, "QUERY > ")
      puts fmt(:query_feedback, "IMAGE #{trim_text(url, MAX_IMAGE_URL_LENGTH)}")
    end

    LLM_MAX_TOOL_CALL_ARGS_LENGTH = 80

    protected def render_llm_tool_call(name, args)
      puts if streaming?

      args_json = begin
        raw = args.as_s? || ""
        raw.empty? ? JSON::Any.new(nil) : JSON.parse(raw)
      rescue
        JSON::Any.new(nil)
      end
      prop_reason = args_json.dig?("reason").try(&.as_s?)
      if reason = prop_reason
        print fmt(:tool_call_reason, "• #{reason}")
      else
        print fmt(:tool_call_reason, "• Calling")
      end
      if prop_reason
        puts fmt(:tool_call_arg_name, "\n  └─ #{name}")
      else
        puts fmt(:tool_call_arg_name, " → #{name}")
      end
      render_args_as_table(args_json, STDOUT)

      puts unless streaming?
    end

    private def render_args_as_table(args, io)
      max_arg_w = 0
      arg_map = [] of NamedTuple(name: String, value: String)

      args.as_h?.try &.each_key do |name|
        next if name == "reason"
        max_arg_w = name.size if name.size > max_arg_w
        val = args[name]
        val = val.as_s? || val.to_json
        val = trim_text(val, LLM_MAX_TOOL_CALL_ARGS_LENGTH)
        arg_map << {name: name, value: val}
      end

      arg_map.each do |arg|
        left = sprintf("     - %*s: ", max_arg_w, arg[:name])
        left_size = left.size
        empty_lines = 0
        io.print fmt(:tool_call_arg_name, left)
        arg[:value].lines.each_with_index do |line, i|
          if i.zero?
            io.print fmt(:tool_call_arg_value, line)
          else
            if line.strip.blank?
              empty_lines += 1
            else
              if empty_lines.positive?
                io.print " (+ #{empty_lines} empty lines)"
                empty_lines = 0
              end
              io.puts
              io.printf "%*s%s", left_size, " ", fmt(:tool_call_arg_value, line)
            end
          end
        end
        if empty_lines.positive?
          io.print " (+ #{empty_lines} empty lines)"
          empty_lines = 0
        end
        io.puts
      end
    end

    private def render_llm_error(err, message : String? = nil)
      if message
        warning_with("#{message}")
      else
        warning_with("#{err.to_json}")
      end
    end

    private def md_renderer
      @md_renderer ||= Termify::Markdown::Renderer.new(
        STDOUT,
        MDR_STYLESHEET,
        on_gather: ->(event : Termify::Markdown::GatherEvent) {
          case event.phase
          when .started?
            progress.label = case event.kind
                             in .table?      then "Receiving table"
                             in .code_block? then "Receiving code"
                             end
            progress.start
          when .finished?
            progress.stop
          end
        }
      )
    end

    private def render_streaming_markdown(text, _starting : Bool, ending : Bool)
      md_renderer << text
      if ending
        md_renderer.reset
      end
    end

    protected def render_llm_text(text, reasoning : Bool, starting : Bool = false, ending : Bool = false)
      if streaming?
        if reasoning
          puts "", fmt(:thinking_content, REASONING_START) if starting
          print fmt(:thinking_content, text)
          puts "", fmt(:thinking_content, REASONING_FINISH) if ending
        else
          render_streaming_markdown(text, starting, ending)
        end
      else
        render_llm_text_block(text, reasoning)
      end
    end

    REASONING_START  = "╭╶╶╶╶╶╶╶╶╶╶< thinking >╶╶╶╶╶╶╶╶╶╶╶"
    REASONING_FINISH = "╰╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶╶"

    private def render_llm_text_block(text, reasoning : Bool)
      puts unless reasoning
      puts fmt(:thinking_content, REASONING_START) if reasoning
      puts markdown_to_term(text)
      puts fmt(:thinking_content, REASONING_FINISH) if reasoning
      puts unless reasoning
    end

    MAX_IMAGE_URL_LENGTH = 72

    private def render_llm_image_url(url)
      puts fmt(:query_feedback, "  IMAGE #{trim_text(url, MAX_IMAGE_URL_LENGTH)}")
      puts
    end

    private def render_mcp_initialized(uri)
      puts fmt(:mcp_feedback, "  INIT MCP connection: #{uri}")
    end

    private def render_mcp_items_found(kind : String, count : Int32)
      puts fmt(:mcp_feedback, "  FOUND #{count} #{kind}")
    end

    private def render_mcp_item_ready(kind : String, item)
      name = item.is_a?(String) ? item : item.name
      puts fmt(:mcp_feedback, "  └─ #{kind}: #{name}")
    end

    MCP_MAX_TOOL_CALL_ARGS_LENGTH = 72

    protected def render_mcp_calling_tool(uri, name, args)
      puts if streaming?
      puts fmt(:mcp_action, "→ MCP CALLING \"#{name}\" at server #{uri}.")
      puts fmt(:mcp_action, "  └─ with: #{trim_text(args.to_s, MCP_MAX_TOOL_CALL_ARGS_LENGTH)}")
    end

    MCP_MAX_TOOL_RESULT_LENGTH = 72

    protected def render_mcp_calling_tool_result(uri, name, result)
      puts fmt(:mcp_action, "  MCP CALL (#{name}) RESULT: #{trim_text(result.to_s, MCP_MAX_TOOL_RESULT_LENGTH)}")
      puts
    end

    private def render_mcp_error(ex)
      error_with "#{ex.class}: #{ex}", markdown: true,
        help: (String.build do |io|
          io.print "```"
          case ex
          when MCPC::ResponseError
            io.puts "json"
            io.puts(JSON.build(indent: 2) { |builder| ex.details.to_json(builder) })
          when MCPC::ResultError
            io.puts "json"
            io.puts(JSON.build(indent: 2) { |builder| ex.data.to_json(builder) })
          else
            io.puts
            io.puts ex.inspect_with_backtrace
          end
          io.puts "```"
        end)
    end

    private def trim_text(text, max_length)
      suffix = ""
      str = text
      if str.size > max_length
        str = str[..max_length]
        suffix = "... >8"
      end
      "#{str}#{suffix}"
    end
  end
end
