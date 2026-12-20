require "colorize"

require "../../llm"
require "mcpc"

module Enkaidu
  # Defines a tool / function from an MCP server
  # Because of an MCP function's input/output schema-only definitions,
  # this class is derived from `LLM::Function`.
  class MCPFunction < LLM::Function
    getter name : String
    getter title : String? = nil
    getter description : String

    # Don't know what the MCP server does, it could be local, it could be remote.
    getter side_effects : LLM::Function::SideEffects = SideEffects::All

    # Accessible to the function's Runner
    protected getter mcpc : McpConnection
    protected getter cli : Session

    @input_schema : JSON::Any

    # Initialize with the MCPC::Tool definition returned by MCP "tools/list", and the
    # McpConnection to use to make the tool call
    def initialize(tool_def : MCPC::Tool, @mcpc, @cli)
      # Extract the function specification from the tool definition
      @origin = mcpc.origin
      @name = tool_def.name
      @title = tool_def.title
      @description = tool_def.description || @name
      @input_schema = validate_input_schema(tool_def.input_schema)
    end

    private EMPTY_PARAMS_SCHEMA = JSON.parse("{ \"type\": \"object\", \"properties\": {}}")

    # Check if the tool definition has no `properties` and fix to specify empty parameters
    # to deal with Open AI protocol requirements.
    private def validate_input_schema(input_schema)
      return input_schema if input_schema["properties"]?
      # Missing `properties` so we need to insert an empty one
      # But without properties there are no parameters; i.e.
      EMPTY_PARAMS_SCHEMA
    end

    # The input schema for the parameters to this function, into the JSON builder.
    def input_json_schema(json : JSON::Builder)
      @input_schema.to_json(json)
    end

    # This defines the runner that is instantiated to
    # execute the function.
    class Runner < LLM::Function::Runner
      private getter func : MCPFunction

      def initialize(@func); end

      # Implement this method to handle the LLM function call, and return a
      # String with the JSON value.
      def execute(args : JSON::Any) : String
        func.cli.renderer.mcp_calling_tool(func.mcpc.uri, func.name, args)
        result = func.cli.with_progress("Calling #{func.name}") do
          func.mcpc.call_tool(func.name, args.as_h)
        end
        result_json = JSON.build do |json|
          json.object do
            json.field "isError", result.error?
            json.field "content" do
              json.array do
                result.content.each do |block|
                  case block
                  when MCPC::UnknownContent
                    block.raw.to_json(json)
                  when MCPC::TextContent, MCPC::ImageContent, MCPC::AudioContent, MCPC::ResourceLink, MCPC::EmbeddedResource
                    block.to_json(json)
                  end
                end
              end
            end
            if sc = result.structured_content
              json.field "structuredContent" do
                sc.to_json(json)
              end
            end
          end
        end
        func.cli.renderer.mcp_calling_tool_result(func.mcpc.uri, func.name, result_json)
        result_json
      rescue ex
        func.cli.handle_mcpc_error(ex)
        "null"
      end
    end

    # Return an instance of this function's Runner
    def new_runner : Runner
      Runner.new(self)
    end

    def to_s(io)
      JSON.build(io) { |json| build_json(json) }
    end

    def to_json
      JSON.build { |json| build_json(json) }
    end

    private def build_json(json : JSON::Builder)
      json.object do
        json.field "name", name
        json.field "description", description
        json.field "title", title
        json.field "inputSchema" do
          input_json_schema(json)
        end
      end
    end
  end
end
