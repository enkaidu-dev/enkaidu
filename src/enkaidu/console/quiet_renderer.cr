require "./renderer"

module Enkaidu::Console
  # A quieter console renderer that suppresses informational messages,
  # detailed tool call arguments, MCP call details, and uses a temporary
  # scroll region for streaming reasoning.
  class QuietRenderer < Renderer
    protected def render_info_with(message, help = nil, markdown = false)
      # Suppressed in quiet mode
    end

    protected def render_llm_tool_call(name, args)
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
      puts fmt(:tool_call_arg_name, " → #{name}")
    end

    protected def render_llm_text(text, reasoning : Bool, starting : Bool = false, ending : Bool = false)
      if streaming? && reasoning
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
        super
      end
    end

    protected def render_mcp_calling_tool(uri, name, args)
      # Suppressed in quiet mode
    end

    protected def render_mcp_calling_tool_result(uri, name, result)
      # Suppressed in quiet mode
    end
  end
end
