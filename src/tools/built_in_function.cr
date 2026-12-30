require "../llm"
require "../enkaidu/session_renderer"
require "../enkaidu/tools/tool_context"
require "./param_names"

module Tools
  # All built-in tools subclass `BuiltInFunction`
  abstract class BuiltInFunction < LLM::LocalFunction
    include Tools::ParamNames

    REASON_DESCRIPTION = "A concise summary describing your intent, as a full capitalized sentence using a gerund."

    # Use the `renderer` for sending output
    getter renderer : Enkaidu::SessionRenderer

    # Optional Enkaidu tool context for accessing session capabilities (e.g. progress)
    property context : Enkaidu::ToolContext? = nil

    # Run a block with a progress indicator if a `ToolContext` is attached.
    def with_progress(label : String, &)
      if ctx = @context
        ctx.with_progress(label) { |progress| yield progress }
      else
        yield nil
      end
    end

    # Create an built-in function instance with a `renderer` and optional `settings`.
    def initialize(@renderer, settings = nil)
      super("Enkaidu Built-ins", settings)

      # All built-in tools ask for a reason for the tool call so that Enkaidu can
      # show a friendly reason
      param PARAM_REASON, required: true, type: Param::Type::Str,
        description: REASON_DESCRIPTION
    end
  end
end
