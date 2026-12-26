require "../../spec_helper"

class DummyFileHelper
  include Tools::FileHelper
end

Spectator.describe Tools::FileHelper do
  subject(:helper) { DummyFileHelper.new }

  describe "#confirm_save_path" do
    it "returns nil when save_as_file is nil" do
      expect(helper.confirm_save_path(nil, false)).to be_nil
    end

    it "allows paths within current directory when not readonly" do
      path = helper.confirm_save_path("some_nonexistent_file.txt", false, readonly: false)
      expect(path).to eq(File.expand_path("some_nonexistent_file.txt"))
    end

    it "rejects paths outside current directory" do
      expect {
        helper.confirm_save_path("../outside.txt", false, readonly: false)
      }.to raise_error(ArgumentError, /not allowed/)
    end

    context "in readonly mode" do
      it "allows paths inside tmp/" do
        path = helper.confirm_save_path("tmp/test_output.txt", false, readonly: true)
        expect(path).to eq(File.expand_path("tmp/test_output.txt"))
      end

      it "rejects paths outside tmp/ even if within current directory" do
        expect {
          helper.confirm_save_path("src/test_output.txt", false, readonly: true)
        }.to raise_error(ArgumentError, /readonly mode.*tmp\//)
      end

      it "rejects paths that start with tmp_other/" do
        expect {
          helper.confirm_save_path("tmp_other/test_output.txt", false, readonly: true)
        }.to raise_error(ArgumentError, /readonly mode.*tmp\//)
      end
    end
  end
end
