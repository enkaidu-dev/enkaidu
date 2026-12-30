require "colorize"

require "../../sucre/mcp_types"
require "../../llm"
require "mcpc"

module Enkaidu
  # Defines a prompt from an MCP server
  class MCPPrompt < MCP::Prompt
    # Accessible to the function's Runner

    @[JSON::Field(ignore: true)]
    protected getter mcpc : McpConnection
    @[JSON::Field(ignore: true)]
    protected getter cli : Session

    delegate origin, to: @mcpc

    # Initialize with the MCPC::Prompt returned by MCP "prompts/list", and the
    # McpConnection to use to make the prompt call
    def initialize(prompt_def : MCPC::Prompt, @mcpc, @cli)
      @name = prompt_def.name
      @title = prompt_def.title
      @description = prompt_def.description || title || name
      @arguments = prompt_def.arguments.try { |args| extract_arguments(args) }
    end

    private def extract_arguments(arg_defs : Array(MCPC::PromptArgument))
      arg_defs.map do |arg_def|
        MCP::Prompt::Argument.new(
          name: arg_def.name,
          title: arg_def.title,
          description: arg_def.description,
          required: arg_def.required? || false
        )
      end
    end

    def render(args : Hash(String, String))
      result = mcpc.get_prompt(name, args)
      json_str = JSON.build do |json|
        json.object do
          if desc = result.description
            json.field "description", desc
          end
          json.field "messages" do
            json.array do
              result.messages.each do |msg|
                json.object do
                  json.field "role", msg.role
                  json.field "content" do
                    case c = msg.content
                    when MCPC::UnknownContent
                      c.raw.to_json(json)
                    when MCPC::TextContent, MCPC::ImageContent, MCPC::AudioContent, MCPC::ResourceLink, MCPC::EmbeddedResource
                      c.to_json(json)
                    end
                  end
                end
              end
            end
          end
        end
      end
      MCP::PromptResult.import(JSON.parse(json_str)["messages"])
    end
  end
end
