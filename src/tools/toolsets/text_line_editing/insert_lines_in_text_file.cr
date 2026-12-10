require "json"
require "../../built_in_function"
require "../../file_helper"

module Tools::TextLineEditing
  # The `InsertLinesInTextFileTool` class defines a tool for inserting text at
  # a specific line in a text file. It ensures the operation is performed securely within the
  # allowed directory, avoiding access to unauthorized paths.
  class InsertLinesInTextFileTool < BuiltInFunction
    name "insert_lines"
    side_effects SideEffects::FileRead | SideEffects::FileWrite

    description "Insert text at a specific location in a text file within the current directory. Valid line numbers are 0 (before first line) through the file's last line number (inclusive), or -1 (append at end)."

    PARAM_LINE           = "line"
    PARAM_TEXT           = "text"
    RESPONSE_NEW_CONTENT = "new_content"

    param PARAM_PATH, type: Param::Type::Str,
      description: "The relative path to the text file to modify.", required: true
    param PARAM_LINE, type: Param::Type::Num,
      description: "The line number after which to insert the text. 0 inserts before the first line. Must be within 0 to the file's line count (inclusive), or -1 to append at the end.", required: true
    param PARAM_TEXT, type: Param::Type::Str,
      description: "The text to insert.", required: true

    runner Runner

    # The Runner class executes the function
    class Runner < LLM::Function::Runner
      include FileHelper

      def execute(args : JSON::Any) : String
        file_path = args[PARAM_PATH]?.try &.as_s? ||
                    return error_response("The required `path` was not specified")
        insert_line = args[PARAM_LINE]?.try &.as_i? ||
                      return error_response("The required `line` was not specified")
        insert_text = args[PARAM_TEXT]?.try &.as_s? ||
                      return error_response("The required `text` was not specified")

        resolved_path = resolve_path(file_path)

        return error_response("The specified path '#{file_path}' is not allowed.") unless within_current_directory?(resolved_path)
        return error_response("The specified file '#{file_path}' does not exist or is not a file.") unless valid_file?(resolved_path)
        return error_response("Cannot edit files in the `#{DELETED_FILES_PATH}` folder.") if path_in_deleted_files_folder?(resolved_path)

        if range_error = validate_line_range(resolved_path, insert_line)
          return error_response(range_error)
        end

        begin
          new_content = build_new_content(resolved_path, insert_line, insert_text)
          File.write(resolved_path, new_content)
          success_response(file_path, new_content)
        rescue e
          error_response("An error occurred while modifying the file: #{e.message}")
        end
      end

      private def build_new_content(resolved_path : String, insert_line : Int, insert_text : String) : String
        if insert_line.negative?
          String.build do |io|
            io << File.read(resolved_path)
            io << insert_text
          end
        else
          String.build do |io|
            line_no = 0
            inserted = false
            File.each_line(resolved_path, chomp: false) do |line|
              if insert_line == line_no # 0-based point
                io << insert_text
                inserted = true
              end
              io << line # un-chomped line includes EOL
              line_no += 1
            end
            io << insert_text if !inserted && insert_line == line_no
          end
        end
      end

      private def validate_line_range(resolved_path : String, insert_line : Int) : String?
        return if insert_line.negative?

        line_count = 0
        File.each_line(resolved_path) { line_count += 1 }
        return "Line number #{insert_line} is out of range (file has #{line_count} lines). Use -1 to append at the end." if insert_line > line_count
        nil
      end

      private def error_response(message)
        {RESPONSE_ERROR => message}.to_json
      end

      private def success_response(file_path, content)
        {RESPONSE_FILE_PATH => file_path, RESPONSE_NEW_CONTENT => content}.to_json
      end
    end
  end
end
