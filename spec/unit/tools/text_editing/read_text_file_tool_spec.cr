require "../../../spec_helper"
require "json"

Spectator.describe Tools::TextEditing::ReadTextFileTool do
  let(:temp_dir) { "spec/tmp_test" }
  let(:file_path) { File.join(temp_dir, "sample.txt") }
  let(:runner) { Tools::TextEditing::ReadTextFileTool::Runner.new }

  before { Dir.mkdir_p(temp_dir) }
  after do
    File.delete?(file_path)
    Dir.delete?(temp_dir)
  end

  # ---- Successful read scenarios ----
  context "reads the entire file without line numbers" do
    let(:original_content) { "line 1\nline 2\nline 3\n" }
    before { File.write(file_path, original_content) }

    it "returns the file content as a string" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [1, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      expect(result["content"]?).to eq(original_content)
    end
  end

  context "reads the entire file with line numbers" do
    let(:original_content) { "first\nsecond\nthird\n" }
    before { File.write(file_path, original_content) }

    it "includes line numbers in output when requested" do
      args = {
        "path"            => file_path,
        "line_numbers" => true,
        "line_range"           => [1, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      lines = result["content"].as_s.split("\n")
      expect(lines.size).to eq(4)
      expect(lines[0]).to match(/^\s*1\tfirst/)
      expect(lines[1]).to match(/^\s*2\tsecond/)
      expect(lines[2]).to match(/^\s*3\tthird/)
    end
  end

  context "reads a specific line range (e.g., lines 2-3)" do
    let(:original_content) { "line 1\nline 2\nline 3\nline 4\n" }
    before { File.write(file_path, original_content) }

    it "returns only the specified lines" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [2, 3],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      expect(result["content"].as_s).to eq("line 2\nline 3\n")
    end
  end

  context "reads lines with line numbers in a range" do
    let(:original_content) { "A\nB\nC\nD\n" }
    before { File.write(file_path, original_content) }

    it "includes line numbers for the specified range" do
      args = {
        "path"            => file_path,
        "line_numbers" => true,
        "line_range"           => [2, 4],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      lines = result["content"].as_s.split("\n")
      expect(lines.size).to eq(3 + 1)
      expect(lines[0]).to match(/^\s*2\tB/)
      expect(lines[1]).to match(/^\s*3\tC/)
      expect(lines[2]).to match(/^\s*4\tD/)
    end
  end

  # ---- Tail-like scenarios (negative indices) ----
  context "reads the last N lines using a negative start index" do
    let(:original_content) { "line 1\nline 2\nline 3\nline 4\n" }
    before { File.write(file_path, original_content) }

    it "returns the last 3 lines with [-3, -1]" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [-3, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      expect(result["content"].as_s).to eq("line 2\nline 3\nline 4\n")
    end

    it "includes absolute line numbers with a negative start" do
      args = {
        "path"            => file_path,
        "line_numbers" => true,
        "line_range"           => [-2, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      lines = result["content"].as_s.split("\n")
      expect(lines.size).to eq(3) # 2 lines + trailing empty
      expect(lines[0]).to match(/^\s*3\tline 3/)
      expect(lines[1]).to match(/^\s*4\tline 4/)
    end

    it "clamps to the entire file when N exceeds the line count" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [-10, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      expect(result["content"].as_s).to eq(original_content)
    end
  end

  context "fails when the file exceeds the max size for line counting" do
    let(:original_content) { "x" * 200 + "\n" }
    before { File.write(file_path, original_content) }

    it "returns an error when the file is larger than the configured limit" do
      runner.max_count_file_size = 50
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [-2, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]).not_to be_nil
      expect(result["error"].as_s).to match(/File is too large to count lines/)
    end
  end

  context "reads a range with a positive start and a negative end (other than -1)" do
    let(:original_content) { "a\nb\nc\nd\ne\n" }
    before { File.write(file_path, original_content) }

    it "returns lines 2 through 4 with [2, -2]" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [2, -2],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      expect(result["content"].as_s).to eq("b\nc\nd\n")
    end
  end

  context "returns an empty string for an impossible range" do
    let(:original_content) { "a\nb\nc\n" }
    before { File.write(file_path, original_content) }

    it "returns empty content when start is after end" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [-1, 1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]?).to be_nil
      expect(result["content"].as_s).to eq("")
    end
  end

  # ---- Error handling scenarios ----
  context "fails when file_path is not provided" do
    it "returns an error" do
      args = {
        "line_numbers" => false,
        "line_range"           => [1, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]).not_to be_nil
      expect(result["error"].as_s).to match(/The required `path` was not specified/)
    end
  end

  context "fails when the specified file does not exist" do
    it "returns an error" do
      args = {
        "path"            => "nonexistent.txt",
        "line_numbers" => false,
        "line_range"           => [1, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]).not_to be_nil
      expect(result["error"]).to match(/The path 'nonexistent.txt' does not exist/)
    end
  end

  context "fails when the path points outside the allowed directory" do
    let(:outside_path) { File.tempname("_outside.txt") }

    it "returns an error" do
      args = {
        "path"            => outside_path,
        "line_numbers" => false,
        "line_range"           => [1, -1],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]).not_to be_nil
      expect(result["error"]).to match(/Access to the specified path '#{Regex.escape(outside_path)}' is not allowed/)
    end
  end

  context "fails when an invalid line_range format is given" do
    let(:original_content) { "content" }
    before { File.write(file_path, original_content) }

    it "returns an error" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => "invalid", # not an array
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]).not_to be_nil
      expect(result["error"]).to match(/The `line_range` must be an array with two integers/)
    end
  end

  context "fails when line_range contains non-integer values" do
    let(:original_content) { "content" }
    before { File.write(file_path, original_content) }

    it "returns an error" do
      args = {
        "path"            => file_path,
        "line_numbers" => false,
        "line_range"           => [1, "two"],
      }
      result_json = runner.execute(JSON.parse(args.to_json))
      result = JSON.parse(result_json).as_h

      expect(result["error"]).not_to be_nil
      expect(result["error"]).to match(/The `line_range` must be an array with two integers/)
    end
  end
end
