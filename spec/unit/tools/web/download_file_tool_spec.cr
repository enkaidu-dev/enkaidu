require "../../../spec_helper"
require "../../../support/enkaidu_session_helpers"
require "file_utils"
require "http"
require "json"

def with_temp_dir(&)
  dir = File.tempname("download_file_spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

Spectator.describe Tools::Web::DownloadFileTool do
  include WebToolSpecHelpers
  include LLMSpecHelpers

  let(:renderer) { WebToolTestRenderer.new }
  let(:settings) { web_tool_settings }
  let(:tool) { Tools::Web::DownloadFileTool.new(renderer, settings) }
  let(:runner) { Tools::Web::DownloadFileTool::Runner.new(tool) }

  describe "metadata" do
    it "has the expected name and side effects" do
      expect(tool.name).to eq("download_file")
      expect(tool.side_effects).to eq(LLM::Function::SideEffects::NetRead | LLM::Function::SideEffects::FileWrite)
    end
  end

  describe "#normalize_content_type" do
    it "lowercases and strips parameters" do
      expect(tool.normalize_content_type("Text/Plain; charset=utf-8")).to eq("text/plain")
      expect(tool.normalize_content_type("IMAGE/PNG")).to eq("image/png")
      expect(tool.normalize_content_type("application/json; charset=UTF-8; boundary=123")).to eq("application/json")
    end
  end

  describe "#mime_allowed?" do
    it "allows default image, audio, text, and json types" do
      expect(tool.mime_allowed?("image/png")).to be_true
      expect(tool.mime_allowed?("audio/mpeg")).to be_true
      expect(tool.mime_allowed?("text/plain; charset=utf-8")).to be_true
      expect(tool.mime_allowed?("text/markdown")).to be_true
      expect(tool.mime_allowed?("text/csv")).to be_true
      expect(tool.mime_allowed?("application/json")).to be_true
    end

    it "rejects disallowed types by default" do
      expect(tool.mime_allowed?("application/pdf")).to be_false
      expect(tool.mime_allowed?("application/octet-stream")).to be_false
      expect(tool.mime_allowed?("video/mp4")).to be_false
      expect(tool.mime_allowed?("")).to be_false
    end

    context "with allowed_mime_types setting" do
      let(:settings) do
        web_tool_settings.tap do |s|
          s["allowed_mime_types"] = ["video/*", "application/pdf"]
        end
      end

      it "allows configured additional types and prefixes" do
        expect(tool.mime_allowed?("video/mp4")).to be_true
        expect(tool.mime_allowed?("application/pdf")).to be_true
        expect(tool.mime_allowed?("application/octet-stream")).to be_false
      end
    end
  end

  describe "#max_size_for" do
    it "returns default per-type max sizes" do
      expect(tool.max_size_for("image/png")).to eq(10_i64 * 1024 * 1024)
      expect(tool.max_size_for("audio/mpeg")).to eq(25_i64 * 1024 * 1024)
      expect(tool.max_size_for("text/plain")).to eq(2_i64 * 1024 * 1024)
      expect(tool.max_size_for("application/json")).to eq(2_i64 * 1024 * 1024)
    end

    context "with max_file_size and max_file_sizes settings" do
      let(:settings) do
        web_tool_settings.tap do |s|
          s["max_file_size"] = 5_i64 * 1024 * 1024
          s["max_file_sizes"] = [
            "image/png=#{1_i64 * 1024 * 1024}",
            "video/*=#{50_i64 * 1024 * 1024}",
          ]
        end
      end

      it "applies per-type overrides and default override" do
        expect(tool.max_size_for("image/png")).to eq(1_i64 * 1024 * 1024)
        expect(tool.max_size_for("video/mp4")).to eq(50_i64 * 1024 * 1024)
        expect(tool.max_size_for("application/pdf")).to eq(5_i64 * 1024 * 1024)
      end
    end
  end

  describe "#process_response" do
    it "streams the response to disk and returns metadata only" do
      with_temp_dir do |dir|
        save_path = File.join(dir, "sample.json")
        body = %({"ok":true})
        headers = HTTP::Headers{"Content-Type" => "application/json; charset=utf-8"}
        response = HTTP::Client::Response.new(200, body_io: IO::Memory.new(body), headers: headers)

        result = parse_run_result(runner.process_response(response, "https://example.com/sample.json", save_path, save_path))

        expect(result[:success]).to be_true
        data = result[:data].as_h
        expect(data["saved_as_file"].as_s).to eq(save_path)
        expect(data["content_type"].as_s).to eq("application/json")
        expect(data["bytes_written"].as_i64).to eq(body.bytesize.to_i64)
        expect(data["url"].as_s).to eq("https://example.com/sample.json")
        expect(data.has_key?("body")).to be_false
        expect(File.read(save_path)).to eq(body)
      end
    end

    it "returns an error for non-200 status codes" do
      with_temp_dir do |dir|
        save_path = File.join(dir, "missing.txt")
        response = HTTP::Client::Response.new(404, body_io: IO::Memory.new("Not found"))

        result = parse_run_result(runner.process_response(response, "https://example.com/missing.txt", save_path, save_path))

        expect(result[:success]).to be_false
        expect(result[:error_msg]).to contain("404")
        expect(File.exists?(save_path)).to be_false
      end
    end

    it "returns an error for disallowed Content-Type" do
      with_temp_dir do |dir|
        save_path = File.join(dir, "doc.pdf")
        headers = HTTP::Headers{"Content-Type" => "application/pdf"}
        response = HTTP::Client::Response.new(200, body_io: IO::Memory.new("%PDF-1.4"), headers: headers)

        result = parse_run_result(runner.process_response(response, "https://example.com/doc.pdf", save_path, save_path))

        expect(result[:success]).to be_false
        expect(result[:error_msg]).to contain("not allowed")
        expect(File.exists?(save_path)).to be_false
      end
    end

    context "when Content-Length exceeds max size" do
      let(:settings) do
        web_tool_settings.tap do |s|
          s["max_file_sizes"] = ["text/plain=10"]
        end
      end

      it "rejects before writing to disk" do
        with_temp_dir do |dir|
          save_path = File.join(dir, "big.txt")
          headers = HTTP::Headers{
            "Content-Type"   => "text/plain",
            "Content-Length" => "100",
          }
          response = HTTP::Client::Response.new(200, body_io: IO::Memory.new("a" * 100), headers: headers)

          result = parse_run_result(runner.process_response(response, "https://example.com/big.txt", save_path, save_path))

          expect(result[:success]).to be_false
          expect(result[:error_msg]).to contain("exceeds maximum allowed size")
          expect(File.exists?(save_path)).to be_false
        end
      end
    end

    context "when streamed body exceeds max size without Content-Length" do
      let(:settings) do
        web_tool_settings.tap do |s|
          s["max_file_sizes"] = ["text/plain=10"]
        end
      end

      it "aborts, deletes partial file, and returns an error" do
        with_temp_dir do |dir|
          save_path = File.join(dir, "streamed.txt")
          headers = HTTP::Headers{"Content-Type" => "text/plain"}
          response = HTTP::Client::Response.new(200, body_io: IO::Memory.new("a" * 50), headers: headers)

          result = parse_run_result(runner.process_response(response, "https://example.com/streamed.txt", save_path, save_path))

          expect(result[:success]).to be_false
          expect(result[:error_msg]).to contain("exceeds maximum allowed size")
          expect(File.exists?(save_path)).to be_false
        end
      end
    end
  end

  describe "#execute validation" do
    it "rejects paths outside the current directory" do
      args = JSON.parse(%({"url": "https://example.com/a.txt", "save_path": "/tmp/outside.txt"}))
      result = parse_run_result(runner.execute(args))

      expect(result[:success]).to be_false
      expect(result[:error_msg]).to contain("not allowed")
    end

    it "rejects overwriting an existing file when overwrite is false" do
      tmp_rel = "tmp/test_download_existing_#{Random.rand(100_000)}.txt"
      Dir.mkdir_p("tmp") unless Dir.exists?("tmp")
      File.write(tmp_rel, "existing")
      begin
        args = JSON.parse(%({"url": "https://example.com/a.txt", "save_path": "#{tmp_rel}"}))
        result = parse_run_result(runner.execute(args))

        expect(result[:success]).to be_false
        expect(result[:error_msg]).to contain("already exists")
      ensure
        File.delete(tmp_rel) if File.exists?(tmp_rel)
      end
    end

    context "in readonly mode" do
      it "rejects non-tmp/ save_paths" do
        with_ollama_envs do
          ro_renderer = EnkaiduWiretapTestRenderer.new
          options = EnkaiduWiretapTestOptions.new(ro_renderer, "ollama")
          runtime = Enkaidu::Runtime.new(options, ro_renderer)
          ro_config = Enkaidu::Config.from_json(%({"session": {"readonly": true}}))
          tool_context = Enkaidu::ToolContext.new(
            renderer: ro_renderer,
            config: ro_config,
            session_manager: runtime.session_manager,
            cordon_policy: runtime.cordon_policy,
          )
          ro_tool = Tools::Web::DownloadFileTool.new(ro_renderer, settings)
          ro_tool.context = tool_context
          ro_runner = Tools::Web::DownloadFileTool::Runner.new(ro_tool)

          args = JSON.parse(%({"url": "https://example.com/a.txt", "save_path": "spec/readonly_test_download.txt"}))
          result = parse_run_result(ro_runner.execute(args))

          expect(result[:success]).to be_false
          expect(result[:error_msg]).to match(/readonly mode.*tmp\//)
        end
      end

      it "allows tmp/ save_paths" do
        with_ollama_envs do
          ro_renderer = EnkaiduWiretapTestRenderer.new
          options = EnkaiduWiretapTestOptions.new(ro_renderer, "ollama")
          runtime = Enkaidu::Runtime.new(options, ro_renderer)
          ro_config = Enkaidu::Config.from_json(%({"session": {"readonly": true}}))
          tool_context = Enkaidu::ToolContext.new(
            renderer: ro_renderer,
            config: ro_config,
            session_manager: runtime.session_manager,
            cordon_policy: runtime.cordon_policy,
          )
          ro_tool = Tools::Web::DownloadFileTool.new(ro_renderer, settings)
          ro_tool.context = tool_context
          ro_runner = Tools::Web::DownloadFileTool::Runner.new(ro_tool)

          tmp_rel = "tmp/readonly_test_download_#{Random.rand(100_000)}.txt"
          args = JSON.parse(%({"url": "http://127.0.0.1:1/a.txt", "save_path": "#{tmp_rel}"}))
          result = parse_run_result(ro_runner.execute(args))

          expect(result[:success]).to be_false
          expect(result[:error_msg]).to_not match(/readonly mode/)
        end
      end
    end
  end
end
