require "http"
require "json"

# Shared scaffolding for the `Tools::Web` tool specs.
#
# The specs run without any network access: response handling is
# exercised by calling the runner's response methods directly with a
# `WebToolTestResponse`, and `#execute` is exercised up to the socket
# boundary (validation and host-policy checks happen before any fetch).

# A no-op renderer for building tools in tests, with a configurable
# permission response and a record of the permission questions asked.
class WebToolTestRenderer < Enkaidu::SessionRenderer
  property permission_response : Enkaidu::SessionRenderer::Permission
  getter permission_questions : Array(String) = [] of String

  def initialize(
    @permission_response = Enkaidu::SessionRenderer::Permission.new(approved: false, remember: false),
  ); end

  def emit(event : Enkaidu::RenderEvent) : Nil; end

  def ask_permission(description, subject,
                     caution : String? = nil, banner : Enkaidu::SessionRenderer::Banner? = nil) : Enkaidu::SessionRenderer::Permission
    @permission_questions << subject.to_s
    @permission_response
  end

  def ask_confirmation?(description, subject,
                        banner : NamedTuple(safe: Bool, message: String)? = nil) : Bool
    true
  end

  def ask_inputs(prompt : Enkaidu::TemplatePrompt | Enkaidu::MCPPrompt, params : Hash? = nil) : Hash(String, String)
    {} of String => String
  end
end

# A canned HTTP response for exercising response-handling methods
# without any network access.
class WebToolTestResponse
  getter status_code : Int32
  getter content_type : String?
  getter body : String

  def initialize(@status_code, @content_type : String? = nil, @body = "")
  end

  def body_io : IO
    io = IO::Memory.new
    io << @body
    io.rewind
    io
  end
end

# Helpers shared by the `Tools::Web` tool specs.
module WebToolSpecHelpers
  # Temp directory used by the web tool specs.
  WEB_TOOL_TEMP_DIR = "spec/tmp_http_web_test"

  # Parse a tool's JSON result string into {success, data, error_msg}.
  def parse_run_result(result_json)
    parsed = JSON.parse(result_json)
    hash = parsed.as_h?
    if hash
      err = hash["error"]?
      if err
        return {success: false, data: parsed, error_msg: err.as_s}
      end
    end
    {success: true, data: parsed, error_msg: nil}
  end

  # Execute a runner with the given string/bool arguments.
  def run_runner(runner, args : Hash(String, String | Bool))
    runner.execute(JSON.parse(args.to_json))
  end

  # Build web-tool settings. Defaults allow fetching loopback hosts
  # without prompting; pass `allowed_hosts: [] of String` to make every
  # host unknown (which triggers the user-permission flow).
  def web_tool_settings(allowed_hosts = ["127.0.0.1"] of String,
                        allow_private_hosts : Bool = true,
                        denied_hosts = [] of String) : LLM::Function::Settings
    LLM::Function::Settings.new.tap do |s|
      s["allowed_hosts"] = allowed_hosts
      s["allow_private_hosts"] = allow_private_hosts
      s["denied_hosts"] = denied_hosts
    end
  end

  # Create a canned HTTP response for the given content type and body.
  def web_response(body, content_type, status_code = 200)
    WebToolTestResponse.new(status_code, content_type, body)
  end

  # Recursively remove the web tools' temp directory, if any.
  def rm_rf_web_tool_temp
    rm_rf_dir(WEB_TOOL_TEMP_DIR) if Dir.exists?(WEB_TOOL_TEMP_DIR)
  end

  # Recursively remove a directory.
  def rm_rf_dir(path)
    Dir.each_child(path) do |entry|
      full = File.join(path, entry)
      if Dir.exists?(full)
        rm_rf_dir(full)
      else
        File.delete?(full)
      end
    end
    Dir.delete?(path)
  end
end
