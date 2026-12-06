require "../../spec_helper"

Spectator.describe Markdown do
  let(:temp_dir) { File.expand_path("tmp_markdown_test") }

  def write_file(name, content)
    path = File.join(temp_dir, name)
    File.write(path, content)
    path
  end

  before do
    Dir.mkdir_p(temp_dir) unless Dir.exists?(temp_dir)
  end

  after do
    Dir.each_child(temp_dir) { |f| File.delete(File.join(temp_dir, f)) }
    Dir.delete(temp_dir) if Dir.exists?(temp_dir)
  end

  describe Markdown::Document do
    let(:source) do
      String.build do |io|
        io << "---\n"
        io << "name: example-skill\n"
        io << "description: An example skill for testing\n"
        io << "enabled: true\n"
        io << "priority: 5\n"
        io << "tags:\n"
        io << "  - one\n"
        io << "  - two\n"
        io << "---\n"
        io << "\n"
        io << "# Body heading\n"
        io << "\n"
        io << "Body paragraph with **markup**.\n"
      end
    end

    let(:path) { write_file("example.md", source) }

    it "parses metadata without loading the body" do
      doc = Markdown::Document.new(path)
      expect(doc.body_loaded?).to be_false
      expect(doc.metadata["name"].as_s).to eq("example-skill")
      expect(doc.get(String, "description")).to eq("An example skill for testing")
      expect(doc.get(Bool, "enabled")).to eq(true)
      expect(doc.get(Int64, "priority")).to eq(5_i64)
      expect(doc.body_loaded?).to be_false
    end

    it "loads the body lazily and memoizes it" do
      doc = Markdown::Document.new(path)
      body = doc.body
      expect(doc.body_loaded?).to be_true
      expect(body).to contain("# Body heading")
      expect(body).to contain("Body paragraph with **markup**")
      expect(doc.body).to be(body)
    end

    it "unloads a memoized body while keeping metadata" do
      doc = Markdown::Document.new(path)
      doc.body
      expect(doc.body_loaded?).to be_true
      doc.unload
      expect(doc.body_loaded?).to be_false
      expect(doc.metadata["name"].as_s).to eq("example-skill")
      expect(doc.body).to contain("# Body heading")
    end

    it "raises from required get for missing keys" do
      doc = Markdown::Document.new(path)
      expect { doc.get(String, "nope") }.to raise_error(Markdown::Error)
      expect(doc["nope"]).to be_nil
    end

    it "raises from required get when the value does not match the type" do
      doc = Markdown::Document.new(path)
      expect { doc.get(Bool, "name") }.to raise_error(Markdown::Error)
    end

    it "returns false from required get when the value is false" do
      disabled = write_file("disabled.md", "---\nenabled: false\n---\n\nbody\n")
      doc = Markdown::Document.new(disabled)
      expect(doc.get(Bool, "enabled")).to be_false
    end

    it "returns nil from optional get for missing keys or type mismatches" do
      doc = Markdown::Document.new(path)
      expect(doc.get(Int64, "nope")).to be_nil
      expect(doc.get(Int64, "name")).to be_nil
    end

    it "exposes nested values through []?" do
      doc = Markdown::Document.new(path)
      tags = doc["tags"]
      expect(tags).not_to be_nil
      expect(tags.not_nil!.as_a.map(&.as_s)).to eq(["one", "two"])
    end

    it "raises when the file has no front-matter" do
      bad = write_file("plain.md", "# Just markdown\n")
      expect { Markdown::Document.new(bad) }.to raise_error(Markdown::MissingFrontMatterError)
    end

    it "raises when front-matter is never closed" do
      bad = write_file("open.md", "---\nname: oops\nno closing delimiter\n")
      expect { Markdown::Document.new(bad) }.to raise_error(Markdown::UnterminatedFrontMatterError)
    end

    it "raises when front-matter is not valid YAML" do
      bad = write_file("invalid.md", "---\nname: [unclosed\n---\n\nbody\n")
      expect { Markdown::Document.new(bad) }.to raise_error(Markdown::InvalidMetadataError)
    end

    it "raises when front-matter is not a mapping" do
      bad = write_file("list.md", "---\n- one\n- two\n---\n\nbody\n")
      expect { Markdown::Document.new(bad) }.to raise_error(Markdown::InvalidMetadataError)
    end

    it "accepts empty front-matter" do
      empty = write_file("empty.md", "---\n---\n\nbody only\n")
      doc = Markdown::Document.new(empty)
      expect(doc.metadata).to be_empty
      expect(doc.body).to contain("body only")
    end

    it "round-trips through save when the body was loaded" do
      doc = Markdown::Document.new(path)
      doc.body
      doc.metadata["name"] = YAML::Any.new("renamed")
      doc.save
      reloaded = Markdown::Document.new(path)
      expect(reloaded.metadata["name"].as_s).to eq("renamed")
      expect(reloaded.metadata["description"].as_s).to eq("An example skill for testing")
      expect(reloaded.body).to contain("Body paragraph with **markup**")
    end

    it "preserves an unloaded on-disk body verbatim on save" do
      quirky = "---\nname: quirky\n---\n\n\nBody with trailing spaces   \n\n\n"
      quirky_body = "\n\nBody with trailing spaces   \n\n\n"
      quirky_path = write_file("quirky.md", quirky)
      doc = Markdown::Document.new(quirky_path)
      expect(doc.body_loaded?).to be_false
      expect(doc.body).to eq(quirky_body)
      doc.unload
      doc.metadata["name"] = YAML::Any.new("quirky-renamed")
      doc.save
      saved = File.read(quirky_path)
      expect(saved).to contain("name: quirky-renamed")
      expect(saved).to end_with(quirky_body)
      reloaded = Markdown::Document.new(quirky_path)
      expect(reloaded.body).to eq(quirky_body)
      expect(reloaded.get(String, "name")).to eq("quirky-renamed")
    end

    it "refreshes the body offset after saving over its own file" do
      doc = Markdown::Document.new(path)
      doc.body
      doc.metadata["name"] = YAML::Any.new("a-much-longer-replacement-name")
      doc.save
      doc.unload
      expect(doc.body_loaded?).to be_false
      expect(doc.body).to contain("Body paragraph with **markup**")
      expect(doc.body).not_to contain("example-skill")
    end

    it "serializes with to_s in a form that round-trips" do
      doc = Markdown::Document.parse(source)
      serialized = doc.to_s
      reloaded = Markdown::Document.parse(serialized, "round_trip.md")
      expect(reloaded.metadata).to eq(doc.metadata)
      expect(reloaded.body).to eq(doc.body)
    end

    it "parses from a string and stays in memory" do
      doc = Markdown::Document.parse("---\nname: mem\n---\n\nIn memory body\n", "virtual.md")
      expect(doc.path).to eq("virtual.md")
      expect(doc.body_loaded?).to be_true
      expect(doc.body).to contain("In memory body")
      doc.unload
      expect(doc.body_loaded?).to be_true
      expect(doc.body).to contain("In memory body")
    end

    it "supports in-memory construction without a path" do
      metadata = {} of String => YAML::Any
      metadata["name"] = YAML::Any.new("standalone")
      doc = Markdown::Document.new(nil, metadata, "Body\n")
      expect(doc.path).to be_nil
      expect(doc.get(String, "name")).to eq("standalone")
      expect { doc.save }.to raise_error(Markdown::Error)
    end
  end

  describe Markdown::Catalog do
    before do
      write_file("b_skill.md", "---\nname: b\n---\n\nBody B\n")
      write_file("a_skill.md", "---\nname: a\n---\n\nBody A\n")
      write_file("broken.md", "no front-matter here\n")
      write_file("notes.txt", "ignored\n")
    end

    it "loads valid documents and reports errors per entry" do
      catalog = Markdown::Catalog.load(temp_dir)
      expect(catalog.entries.size).to eq(3)
      expect(catalog.documents.map(&.get(String, "name"))).to eq(["a", "b"])
      broken = catalog.entries.find { |e| e.path.ends_with?("broken.md") }
      expect(broken).not_to be_nil
      expect(broken.not_nil!.valid?).to be_false
      expect(broken.not_nil!.error).to be_a(Markdown::MissingFrontMatterError)
    end

    it "accepts a custom glob" do
      catalog = Markdown::Catalog.load(temp_dir, "*.txt")
      expect(catalog.entries.size).to eq(1)
      expect(catalog.documents).to be_empty
    end
  end
end
