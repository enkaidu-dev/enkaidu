require "../../tools/built_in_function"
require "./tool_context"

module Enkaidu
  # All built-in tools subclass `BuiltInFunction`
  abstract class SessionBuiltInFunction < LLM::LocalFunction
    include Tools::ParamNames

    # Use the context to access Enkaidu capabilities
    protected getter context : ToolContext

    # Create an Enkaidu context-specific built-in function type.
    def initialize(@context : ToolContext)
      super("Session Built-ins",
        settings: context.config.tool_settings_by_name(self.name))

      # All built-in tools ask for a reason for the tool call so that Enkaidu can
      # show a friendly reason
      param PARAM_REASON, required: true, type: Param::Type::Str,
        description: Tools::BuiltInFunction::REASON_DESCRIPTION
    end

    # Define the method that is used to create the SessionBuiltInFunction::Runner
    macro runner(runner_type)
      # Return an instance of this function's Runner
      def new_runner : Runner
        {{ runner_type }}.new(self)
      end
    end

    # This defines the runner for implementations of `SessionBuiltInFunction`,
    # defined with `F` so subclasses can specify their respective
    # `SessionBuiltInFunction` subclass.
    abstract class Runner(F) < LLM::Function::Runner
      protected getter func : F

      def initialize(@func); end

      # Create an error response as a JSON string
      protected def error_response(message)
        {error: message}.to_json
      end
    end
  end
end
