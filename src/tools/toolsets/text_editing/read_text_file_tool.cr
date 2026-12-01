require "json"
require "../../built_in_function"
require "../../file_helper"

module Tools::TextEditing
  # The `ReadTextFileTool` class defines a tool for reading all the text
  # from a file. It ensures the operation is performed securely within the
  # allowed directory, avoiding access to unauthorized paths.
  class ReadTextFileTool < BuiltInFunction
    PARAM_LINE_NUMBERS = "line_numbers"
    PARAM_LINE_RANGE   = "line_range"

    name "read_text"
    side_effects SideEffects::FileRead

    # Provide a description for the tool
    description "Read the contents of a text file within the current directory. " \
                "Read the entire file, a specific range of lines, or the last N lines (like `tail`)."

    # Define the acceptable parameter using the `param` method
    param PARAM_PATH, type: Param::Type::Str, required: true,
      description: "The path to the text file to read."
    param PARAM_LINE_NUMBERS, type: Param::Type::Bool, required: false,
      description: "Optional. Set to true to include line numbers, like `cat -n`. Defaults to false."
    param PARAM_LINE_RANGE, type: Param::Type::Arr, required: false,
      description: "Optional. An array of two integers [start, end] specifying which lines to read. " \
                   "Line numbers are 1-indexed. Negative values count from the end of the file " \
                   "(-1 is the last line, -2 is the second-to-last, etc.), e.g. [-10, -1] returns the last 10 lines " \
                   "(similar to `tail -10`). Defaults to [1, -1] for the entire file."

    runner Runner

    # The Runner class executes the function
    class Runner < LLM::Function::Runner
      include FileHelper

      MAX_COUNT_FILE_SIZE = 1_073_741_824i64 # 1 GiB

      @max_count_file_size : Int64 = MAX_COUNT_FILE_SIZE

      def max_count_file_size=(value : Int64)
        @max_count_file_size = value
      end

      # ameba:disable Metrics/CyclomaticComplexity: Clear without splitting up
      def execute(args : JSON::Any) : String
        file_path = args[PARAM_PATH]?.try(&.as_s?).try(&.strip) ||
                    return error_response("The required `path` was not specified")

        line_numbers = args[PARAM_LINE_NUMBERS]?.try &.as_bool? || false
        line_range = if range = args[PARAM_LINE_RANGE]?
                       if (arr = range.as_a?) && arr.size == 2 && (line_start = arr[0]?.try(&.as_i?)) && (line_end = arr[1]?.try(&.as_i?))
                         [line_start, line_end]
                       else
                         return error_response("The `line_range` must be an array with two integers.")
                       end
                     else
                       [1, -1] # entire file
                     end

        return error_response("The required `path` must not be empty") if file_path.empty?

        resolved_path = resolve_path(file_path)

        return error_response("Access to the specified path '#{file_path}' is not allowed.") unless within_current_directory?(resolved_path)
        return error_response("The path '#{file_path}' does not exist.") unless valid_path?(resolved_path)
        return error_response("The path '#{file_path}' is not a file.") unless valid_file?(resolved_path)
        return error_response("The file '#{file_path}' is not a text file.") unless text_file?(resolved_path)

        begin
          content = read_text_file(resolved_path, line_numbers, line_range)
          success_response(file_path, content)
        rescue e
          error_response("An error occurred while reading the file: #{e.message}")
        end
      end

      # ameba:disable Metrics/CyclomaticComplexity: Clear without splitting up
      private def read_text_file(resolved_path, line_numbers : Bool, line_range)
        start_line = line_range.first
        end_line = line_range.last

        # Fast path: whole file, no line numbers.
        if !line_numbers && start_line == 1 && end_line == -1
          return File.read(resolved_path)
        end

        # Negative indices (other than -1 for end meaning "to end") require the total line count.
        needs_counting = start_line.negative? || (end_line.negative? && end_line != -1)

        if needs_counting
          file_size = File.size(resolved_path)
          if file_size > @max_count_file_size
            raise "File is too large to count lines (#{file_size} bytes exceeds limit of #{@max_count_file_size} bytes)"
          end

          total = 0
          File.each_line(resolved_path, chomp: false) { |line| total += 1 }

          abs_start = start_line.negative? ? total + start_line + 1 : start_line
          abs_end =
            if end_line == -1
              total
            elsif end_line.negative?
              total + end_line + 1
            else
              end_line
            end
          abs_start = 1 if abs_start < 1
          abs_end = total if abs_end > total
          abs_end = 0 if abs_end < 1

          return "" if abs_start > abs_end

          start_line = abs_start
          end_line = abs_end
        end

        # Streaming path: positive start, end is either positive or -1 ("to end").
        String.build do |io|
          line_no = 0
          File.each_line(resolved_path, chomp: false) do |line|
            line_no += 1
            if line_no >= start_line && (end_line == -1 || line_no <= end_line)
              io.printf("%6d\t", line_no) if line_numbers
              io << line
            end
          end
        end
      end

      # Create a success response as a JSON string
      def success_response(file_path, content)
        {
          RESPONSE_FILE_PATH => file_path,
          RESPONSE_CONTENT   => content,
        }.to_json
      end

      # Create an error response as a JSON string
      private def error_response(message)
        {RESPONSE_ERROR => message}.to_json
      end
    end
  end
end
