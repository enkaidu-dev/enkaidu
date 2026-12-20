require "json"
require "http"
require "uri"

require "./http_get"
require "../../file_helper"

module Tools::Web
  # The `DownloadFileTool` class defines a tool for downloading files from URLs
  # directly to disk with MIME-type allowlist and per-type size enforcement.
  class DownloadFileTool < HttpGet
    include FileHelper

    PARAM_SAVE_PATH = "save_path"
    PARAM_OVERWRITE = "overwrite"

    RESPONSE_SAVED_AS_FILE = "saved_as_file"
    RESPONSE_CONTENT_TYPE  = "content_type"
    RESPONSE_BYTES_WRITTEN = "bytes_written"
    RESPONSE_URL           = "url"

    SETTING_ALLOWED_MIME_TYPES = "allowed_mime_types"
    SETTING_MAX_FILE_SIZE      = "max_file_size"
    SETTING_MAX_FILE_SIZES     = "max_file_sizes"

    DEFAULT_MAX_FILE_SIZE  = 2_i64 * 1024 * 1024  # 2 MiB
    DEFAULT_IMAGE_MAX_SIZE = 10_i64 * 1024 * 1024 # 10 MiB
    DEFAULT_AUDIO_MAX_SIZE = 25_i64 * 1024 * 1024 # 25 MiB
    DEFAULT_TEXT_MAX_SIZE  = 2_i64 * 1024 * 1024  # 2 MiB

    DEFAULT_ALLOWED_MIME_TYPES = [
      "image/*",
      "audio/*",
      "text/*",
      "application/json",
    ]

    DEFAULT_MIME_MAX_SIZES = {
      "image/*"          => DEFAULT_IMAGE_MAX_SIZE,
      "audio/*"          => DEFAULT_AUDIO_MAX_SIZE,
      "text/*"           => DEFAULT_TEXT_MAX_SIZE,
      "application/json" => DEFAULT_TEXT_MAX_SIZE,
    }

    name "download_file"
    side_effects SideEffects::NetRead | SideEffects::FileWrite

    description <<-DESC
      Downloads a file from a given URL and saves it to disk at `save_path`.
      Validates the response Content-Type against an allowlist and enforces maximum file size limits.
      Returns metadata (`saved_as_file`, `content_type`, `bytes_written`, `url`) without returning file contents.
      DESC

    param PARAM_URL, type: Param::Type::Str,
      description: "The URL to download the file from.",
      required: true

    param PARAM_SAVE_PATH, type: Param::Type::Str,
      description: "The relative file path where the downloaded file will be saved.",
      required: true

    param PARAM_OVERWRITE, type: Param::Type::Bool,
      description: "Optional flag to overwrite an existing file; default is false.",
      required: false

    param PARAM_USER_AGENT, type: Param::Type::Str,
      description: "Optional user agent header; default is Firefox for macOS.",
      required: false

    def normalize_content_type(raw : String) : String
      raw.split(';', 2).first.strip.downcase
    end

    def allowed_mime_types : Array(String)
      types = DEFAULT_ALLOWED_MIME_TYPES.dup
      if extra = extract_setting(SETTING_ALLOWED_MIME_TYPES)
        extra.each do |mime|
          normalized = normalize_content_type(mime)
          types << normalized unless normalized.empty? || types.includes?(normalized)
        end
      end
      types
    end

    def mime_matches?(content_type : String, pattern : String) : Bool
      normalized_pattern = normalize_content_type(pattern)
      if normalized_pattern.ends_with?("/*")
        prefix = normalized_pattern[0...-1]
        content_type.starts_with?(prefix)
      else
        content_type == normalized_pattern
      end
    end

    def mime_allowed?(content_type : String) : Bool
      normalized = normalize_content_type(content_type)
      return false if normalized.empty?

      allowed_mime_types.any? { |pattern| mime_matches?(normalized, pattern) }
    end

    def default_max_file_size : Int64
      case val = settings.try &.[SETTING_MAX_FILE_SIZE]?
      when Int
        val.to_i64
      else
        DEFAULT_MAX_FILE_SIZE
      end
    end

    def max_size_for(content_type : String) : Int64
      normalized = normalize_content_type(content_type)

      # Check custom per-type overrides first
      case custom_sizes = settings.try(&.[SETTING_MAX_FILE_SIZES]?)
      when Hash
        custom_sizes.each do |pattern, size|
          if normalize_content_type(pattern.to_s) == normalized && size.is_a?(Int)
            return size.to_i64
          end
        end
        custom_sizes.each do |pattern, size|
          if mime_matches?(normalized, pattern.to_s) && size.is_a?(Int)
            return size.to_i64
          end
        end
      when Array(String)
        parsed = parse_size_entries(custom_sizes)
        if exact = parsed[normalized]?
          return exact
        end
        parsed.each do |pattern, size|
          return size if mime_matches?(normalized, pattern)
        end
      end

      # Check default per-type sizes
      if exact = DEFAULT_MIME_MAX_SIZES[normalized]?
        return exact
      end
      DEFAULT_MIME_MAX_SIZES.each do |pattern, size|
        return size if mime_matches?(normalized, pattern)
      end

      default_max_file_size
    end

    private def parse_size_entries(entries : Array(String)) : Hash(String, Int64)
      result = {} of String => Int64
      entries.each do |entry|
        parts = entry.split(/[:=]/, 2)
        next unless parts.size == 2
        if size = parts[1].strip.to_i64?
          result[normalize_content_type(parts[0])] = size
        end
      end
      result
    end

    def new_runner : Runner
      Runner.new(self)
    end

    class Runner < HttpGet::BaseRunner
      BUFFER_SIZE = 8192

      protected def download_func : DownloadFileTool
        func.as(DownloadFileTool)
      end

      def execute(args : JSON::Any) : String
        url = args[PARAM_URL]?.try(&.as_s?) || return error_response("The required URL was not specified")
        save_path = args[PARAM_SAVE_PATH]?.try(&.as_s?) || return error_response("The required save_path was not specified")
        overwrite = args[PARAM_OVERWRITE]?.try(&.as_bool?) || false
        user_agent = args[PARAM_USER_AGENT]?.try(&.as_s?) || USER_AGENT

        resolved_path = download_func.resolve_path(save_path)
        if path_error = validate_save_path(save_path, resolved_path, overwrite)
          return path_error
        end

        headers = HTTP::Headers{"User-Agent" => user_agent}
        check_host_policy!(url)

        download(url, headers, save_path, resolved_path)
      rescue ex : HostPolicy::Error
        error_response(ex)
      end

      private def validate_save_path(save_path : String, resolved_path : String, overwrite : Bool) : String?
        unless download_func.within_current_directory?(resolved_path)
          return error_response("Access to the specified path '#{save_path}' is not allowed.")
        end
        readonly = download_func.context.try(&.config.session.try(&.readonly?)) || false
        if readonly && !download_func.path_in_tmp_folder?(resolved_path)
          return error_response("In readonly mode, saving is only allowed in the `tmp/` folder (cannot save to '#{save_path}').")
        end
        if download_func.path_in_deleted_files_folder?(save_path)
          return error_response("Access to the specified path '#{save_path}' is not allowed.")
        end
        if File.exists?(resolved_path) && !overwrite
          return error_response("File '#{save_path}' already exists and overwrite is false.")
        end
        nil
      end

      private def check_host_policy!(url : String) : Nil
        uri = URI.parse(url)
        func.host_policy.check!(uri)
      rescue ex : HostPolicy::HostUnknownError
        perm = ask_user_permission(url)
        if host = URI.parse(url).host
          if perm.approved?
            func.host_policy.always_allow(host) if perm.remember?
          else
            func.host_policy.always_deny(host) if perm.remember?
            raise ex
          end
        end
      end

      def process_response(response : HTTP::Client::Response, url : String, save_path : String, resolved_path : String) : String
        unless response.status_code == 200
          return error_response("HTTP request failed with status: #{response.status_code}")
        end

        raw_ctype = response.headers["Content-Type"]? || response.content_type
        if raw_ctype.nil? || raw_ctype.empty?
          return error_response("HTTP response did not include a Content-Type header.")
        end

        ctype = download_func.normalize_content_type(raw_ctype)
        unless download_func.mime_allowed?(ctype)
          return error_response("Content-Type '#{ctype}' is not allowed.")
        end

        max_bytes = download_func.max_size_for(ctype)
        if content_length = response.headers["Content-Length"]?.try(&.to_i64?)
          if content_length > max_bytes
            return error_response("File size (#{content_length} bytes) exceeds maximum allowed size (#{max_bytes} bytes) for '#{ctype}'.")
          end
        end

        stream_to_file(response, url, save_path, resolved_path, ctype, max_bytes)
      end

      private def stream_to_file(response : HTTP::Client::Response, url : String, save_path : String, resolved_path : String, ctype : String, max_bytes : Int64) : String
        parent = Path.new(resolved_path).parent
        Dir.mkdir_p(parent) unless Dir.exists?(parent)

        bytes_written = 0_i64
        buffer = Bytes.new(BUFFER_SIZE)

        File.open(resolved_path, "wb") do |file|
          loop do
            bytes_read = response.body_io.read(buffer)
            break if bytes_read == 0

            bytes_written += bytes_read
            if bytes_written > max_bytes
              file.close
              File.delete(resolved_path) if File.exists?(resolved_path)
              return error_response("Downloaded size exceeds maximum allowed size (#{max_bytes} bytes) for '#{ctype}'.")
            end

            file.write(buffer[0, bytes_read])
          end
        end

        {
          RESPONSE_SAVED_AS_FILE => save_path,
          RESPONSE_CONTENT_TYPE  => ctype,
          RESPONSE_BYTES_WRITTEN => bytes_written,
          RESPONSE_URL           => url,
        }.to_json
      rescue ex
        File.delete(resolved_path) if File.exists?(resolved_path)
        error_response("An error occurred while writing the file: #{ex.message}")
      end

      private def download(url : String, headers : HTTP::Headers, save_path : String, resolved_path : String) : String
        http_get(url, headers) do |response|
          process_response(response, url, save_path, resolved_path)
        end
      rescue e
        File.delete(resolved_path) if File.exists?(resolved_path)
        error_response("An error occurred while making the HTTP request: #{e.message}")
      end
    end
  end
end
