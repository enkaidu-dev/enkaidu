require "mcpc"
require "uri"

module Enkaidu
  class McpConnection
    getter client : MCPC::Client
    getter uri : String
    getter origin : String
    getter config_name : String?

    delegate close, list_tools, call_tool, list_prompts, get_prompt, server, to: @client

    def initialize(@client : MCPC::Client, @uri : String, origin : String? = nil, @config_name : String? = nil)
      @origin = origin || URI.parse(@uri).host || @uri
    end
  end
end
