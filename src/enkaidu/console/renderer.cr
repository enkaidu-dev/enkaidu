require "colorize"
require "termify"

require "./style_sheet"
require "./input_reader"

require "../session_renderer"

module Enkaidu::Console
  # This class is responsible for rendering console outputs.
  class Renderer < SessionRenderer
    include StyleApplicator

    property? quiet = false

    private getter progress : Progress = Progress.new("Engaging")

    private getter term_scroll_region = Termify::ScrollRegion.new(Termify.terminal, 5)

    # Call when exiting Enkaidu, especially on interrupts, to clean
    # up interim terminal state
    def reset
      term_scroll_region.stop if term_scroll_region.active?
    end

    def emit(event : RenderEvent)
      case event
      in InfoEvent                 then render_info_with(event.message, event.help, event.markdown?)
      in WarningEvent              then render_warning_with(event.message, event.help, event.markdown?)
      in ErrorEvent                then render_error_with(event.message, event.help, event.markdown?)
      in RespondEvent              then render_respond_with(event.message, event.help, event.markdown?)
      in UserQueryTextEvent        then render_user_query_text(event.query, event.via_query_queue?)
      in UserQueryImageUrlEvent    then render_user_query_image_url(event.url)
      in TimeElapsedEvent          then render_time_elapsed(event.duration, event.label)
      in SessionResetEvent         then render_session_reset(event.old_session, event.new_session)
      in SessionPushedEvent        then render_session_pushed(event.depth, event.keep_tools?, event.keep_prompts?, event.keep_history?)
      in SessionPoppedEvent        then render_session_popped(event.depth)
      in SessionStackNewEvent      then render_session_stack_new(event.name)
      in SessionStackChangedEvent  then render_session_stack_changed(event.name)
      in LlmToolCallEvent          then render_llm_tool_call(event.name, event.args)
      in LlmTextEvent              then render_llm_text(event.text, event.reasoning?, event.starting?, event.ending?)
      in LlmTextBlockEvent         then render_llm_text_block(event.text, event.reasoning?)
      in LlmImageUrlEvent          then render_llm_image_url(event.url)
      in LlmErrorEvent             then render_llm_error(event.err, event.message)
      in McpInitializedEvent       then render_mcp_initialized(event.uri)
      in McpToolsFoundEvent        then render_mcp_tools_found(event.count)
      in McpToolReadyEvent         then render_mcp_tool_ready(event.function)
      in McpPromptsFoundEvent      then render_mcp_prompts_found(event.count)
      in McpPromptReadyEvent       then render_mcp_prompt_ready(event.prompt)
      in McpCallingToolEvent       then render_mcp_calling_tool(event.uri, event.name, event.args)
      in McpCallingToolResultEvent then render_mcp_calling_tool_result(event.uri, event.name, event.result)
      in McpErrorEvent             then render_mcp_error(event.ex)
      end
    end

    # Internal input for prompt args
    private def input
      @input ||= InputReader.new("> ", styler: self)
    end

    private macro mdr_heading_style(prefix = "", underline = false)
      {
        bold: true,
        underline: {{ underline }},
        {% unless prefix.empty? %}
        line_prefix: "#{{{ prefix }}} ".colorize(:dark_gray).to_s,
        {% end %}
        newline_before: true, newline_after: true,
      }
    end

    # Markdown rendering stylesheet for use with Termify
    MDR_STYLESHEET = Termify::Markdown::Stylesheet.new(
      {
        :h1          => mdr_heading_style(prefix: "#"),
        :h2          => mdr_heading_style(prefix: "##"),
        :h3          => mdr_heading_style(prefix: "###"),
        :h4          => mdr_heading_style(prefix: "####"),
        :h5          => mdr_heading_style(prefix: "----"),
        :h6          => mdr_heading_style(underline: true),
        "code_block" => {
          highlight_theme: "catppuccin-macchiato",
        },
        :code_inline => {fg: "cyan"},
        :html_tag    => {dim: true},
        :block_html  => {dim: true},
        :table       => {fg: "white"},
        :block_quote => {
          line_prefix: "▌ ",
          newline_before: true, newline_after: true,
        },
      },
      # Pick up styles for those elements we don't define
      merge: Termify::Markdown::Stylesheet.default
    )

    # Render Markdown to string using Termify
    def markdown_to_term(text)
      String.build do |str_io|
        Termify.render_markdown(str_io, style_sheet: MDR_STYLESHEET) do |io|
          io << text.to_s
        end
      end
    end

    private def prepare_text(help, markdown)
      markdown ? markdown_to_term(help.to_s) : help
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

    private def render_info_with(message, help = nil, markdown = false)
      return if quiet?
      STDERR.print fmt(:info_tag, "INFO"), " "
      STDERR.puts fmt(:info, message)
      return unless help
      err_puts_text help, markdown
    end

    private def render_warning_with(message, help = nil, markdown = false)
      STDERR.print fmt(:warning_tag, "WARN"), " "
      STDERR.puts fmt(:warning, message)
      return unless help
      err_puts_text help, markdown
    end

    private def render_error_with(message, help = nil, markdown = false)
      STDERR.print fmt(:error_tag, "ERROR"), " "
      STDERR.puts fmt(:error, message)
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

    private def render_user_query_image_url(url)
      print fmt(:query_prefix_by_user, "QUERY > ")
      puts fmt(:query_feedback, "IMAGE #{trim_text(url, MAX_IMAGE_URL_LENGTH)}")
    end

    # Prompt the user with an allow once / allow / deny request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    def ask_permission(description,
                       subject : String | Array(String),
                       caution : String? = nil,
                       banner : Banner? = nil) : Permission
      render_banner(banner) if banner
      puts fmt(:confirm_question, "  CONFIRM: #{description}\n")
      subjects = if subject.is_a? String
                   [subject]
                 else
                   subject # already array
                 end
      subjects.each do |str|
        puts fmt(:confirm_content, "  > #{str}")
      end

      puts
      puts fmt(:confirm_question, "  #{caution}\n") if caution
      print fmt(:confirm_question, permission_options)
      response = STDIN.raw &.read_char
      puts fmt(:confirm_input, response.to_s)

      Permission.new(
        approved: ['a', 'A'].includes?(response),
        remember: ['A', 'D'].includes?(response),
      )
    end

    private def permission_options : String
      String.build do |io|
        io << "  ("
        io << fmt(:confirm_hotkey, "d") << ')' << "eny / ("
        io << fmt(:confirm_hotkey, "a") << ')' << "llow / Always ("
        io << fmt(:confirm_hotkey, "D") << ')' << "eny / Always ("
        io << fmt(:confirm_hotkey, "A") << ')' << "llow [d/a/D/A] "
      end
    end

    private def render_question(description, subject : String | Array(String), banner : Banner?)
      if banner
        style = banner.safe? ? :confirm_banner_safe : :confirm_banner_unsafe
        msg = banner.message
        bar = "─" * msg.size
        puts fmt(style, <<-BANNER)
          ┌#{bar}┐
          │#{msg}│
          └#{bar}┘
          BANNER
      end

      puts fmt(:confirm_question, "  APPROVE: #{description}\n")
      subjects = if subject.is_a? String
                   [subject]
                 else
                   subject # already array
                 end
      subjects.each do |str|
        puts fmt(:confirm_content, "  > #{str}")
      end
    end

    # Prompt the user with a confirmation request for security confirmation
    # by presenting the `description` followed by the `subject` of the question.
    # The renderer should further emphasize the `subject` when presenting the question.
    # @return True to confirm, false otherwise.
    def ask_confirmation?(description, subject : String | Array(String),
                          banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
      render_question(
        description,
        subject,
        banner ? Banner.new(safe: banner[:safe], message: banner[:message]) : nil)
      puts

      puts fmt(:confirm_question, "  Please review carefully for any operations that could adversely affect your system.\n")
      print fmt(:confirm_question, "  Allow? [y/N] ")
      response = STDIN.raw &.read_char
      puts fmt(:confirm_input, response.to_s)

      ['y', 'Y'].includes?(response)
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

    LLM_MAX_TOOL_CALL_ARGS_LENGTH = 80

    private def render_llm_tool_call(name, args)
      puts if streaming? unless quiet?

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
      if quiet?
        puts fmt(:tool_call_arg_name, " → #{name}")
      else
        if prop_reason
          puts fmt(:tool_call_arg_name, "\n  └─ #{name}")
        else
          puts fmt(:tool_call_arg_name, " → #{name}")
        end
        render_args_as_table(args_json, STDOUT)
      end

      puts unless streaming? || quiet?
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

    private def render_llm_text(text, reasoning : Bool, starting : Bool = false, ending : Bool = false)
      if streaming?
        if reasoning
          if quiet?
            # Use a mini-scroll region in quiet mode, and then erase it.
            if starting
              puts fmt(:thinking_content, REASONING_START)
              term_scroll_region.start
            end
            print fmt(:thinking_content, text)
            if ending
              puts "", fmt(:thinking_content, REASONING_FINISH)
              STDOUT.flush
              sleep 100.milliseconds
              term_scroll_region.stop(top: true)
              print Termify::ANSI::Cursor.up(1)
              print Termify::ANSI::Clear.screen(Termify::ANSI::Erase::After)
              STDOUT.flush
            end
          else
            puts "", fmt(:thinking_content, REASONING_START) if starting
            print fmt(:thinking_content, text)
            puts "", fmt(:thinking_content, REASONING_FINISH) if ending
          end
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

    private def render_mcp_tools_found(count)
      puts fmt(:mcp_feedback, "  FOUND #{count} tools")
    end

    private def render_mcp_tool_ready(function)
      name = function.is_a?(String) ? function : function.name
      puts fmt(:mcp_feedback, "  └─ function: #{name}")
    end

    private def render_mcp_prompts_found(count)
      puts fmt(:mcp_feedback, "  FOUND #{count} prompts")
    end

    private def render_mcp_prompt_ready(prompt)
      name = prompt.is_a?(String) ? prompt : prompt.name
      puts fmt(:mcp_feedback, "  └─ prompt: #{name}")
    end

    # Show parameter input prompt, and either present value if any or
    # ask for value
    private def ask_param_input(name, description, value)
      text = if description
               "    #{name} [#{description}] :"
             else
               "    #{name} : "
             end
      puts fmt(:prompt_question, text)
      input.label = fmt(:prompt_input, "    > ")
      if value
        input.prompt(STDOUT, 0, true)
        puts fmt(:prompt_auto_input, value)
      else
        value = input.read_next
      end
      value
    end

    private def ask_prompt_inputs(prompt, params : Hash? = nil) : Hash(String, String)
      text = <<-PREFIX
        #{prompt.description}

        PREFIX
      puts fmt(:prompt_content, text)

      arg_inputs = {} of String => String
      prompt.arguments.try &.each do |arg|
        unless (value = ask_param_input(
                 arg.name,
                 arg.description,
                 params.try(&.[arg.name]?).try(&.to_s))).nil?
          arg_inputs[arg.name] = value
        end
      end
      puts
      arg_inputs
    end

    def ask_inputs(prompt : TemplatePrompt | MCPPrompt, params : Hash? = nil) : Hash(String, String)
      case prompt
      when MCPPrompt
        ask_prompt_inputs(prompt)
      when TemplatePrompt
        ask_prompt_inputs(prompt, params)
      else
        {} of String => String
      end
    end

    MCP_MAX_TOOL_CALL_ARGS_LENGTH = 72

    private def render_mcp_calling_tool(uri, name, args)
      unless quiet?
        puts if streaming?
        puts fmt(:mcp_action, "→ MCP CALLING \"#{name}\" at server #{uri}.")
        puts fmt(:mcp_action, "  └─ with: #{trim_text(args.to_s, MCP_MAX_TOOL_CALL_ARGS_LENGTH)}")
      end
    end

    MCP_MAX_TOOL_RESULT_LENGTH = 72

    private def render_mcp_calling_tool_result(uri, name, result)
      unless quiet?
        puts fmt(:mcp_action, "  MCP CALL (#{name}) RESULT: #{trim_text(result.to_s, MCP_MAX_TOOL_RESULT_LENGTH)}")
        puts
      end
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
