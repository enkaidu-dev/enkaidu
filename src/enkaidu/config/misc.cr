module Enkaidu
  class Config
    # Debug configuration settings for Enkaidu.
    class Debug < ConfigSerializable
      getter? trace_mcp = false
    end

    class Console < ConfigSerializable
      alias StyleSheet = Hash(String, NamedTuple(
        fg: String | UInt8 | Tuple(UInt8, UInt8, UInt8),
        bg: String | UInt8 | Tuple(UInt8, UInt8, UInt8)?,
        format: Array(String)?))

      # Example:
      # style_sheet:
      #   response:
      #     fg: "magenta"
      #     format: [ "bold" ]
      getter style_sheet : StyleSheet?
    end

    # Configuration for the MCP Server.
    class MCPServer < ConfigSerializable
      getter url : String
      getter transport : String = "auto"
      getter bearer_auth_token : String?
    end

    class SystemPrompt < ConfigSerializable
      getter template : String
      getter description : String?
    end

    alias Macro = RawMacro

    class Prompt < ConfigSerializable
      class Arg < ConfigSerializable
        getter description : String
      end

      getter description : String
      getter arguments : Hash(String, Arg)?
      getter template : String
    end
  end
end
