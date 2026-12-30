module Markdown
  # A Markdown document with YAML front-matter.
  #
  # File-backed documents are constructed by reading ONLY the front-matter
  # (line-by-line until the closing delimiter), so constructing thousands of
  # them is cheap; the Markdown body is never buffered until `body` is
  # called, and `unload` releases it again while keeping metadata resident.
  class Document
    FRONT_MATTER_DELIMITER = "---"

    getter path : String?
    getter metadata : Metadata

    @body : String?
    @body_offset : Int64?

    # File-backed document: parses the front-matter eagerly and records the
    # byte offset of the body within the file. Raises Markdown::Error
    # subclasses when the envelope is malformed.
    def initialize(path : String | Path)
      path_str = path.to_s
      metadata, offset = self.class.read_file(path_str)
      @path = path_str
      @metadata = metadata
      @body_offset = offset
    end

    # In-memory document (e.g. an envelope received over a wire protocol):
    # metadata and body are already in hand, there is no file to read from.
    def initialize(path : String?, metadata : Metadata, body : String)
      @path = path
      @metadata = metadata
      @body = body
      @body_offset = nil
    end

    # Parses a document from an in-memory string that already contains the
    # full envelope (front-matter + body). The resulting document is
    # in-memory: its body is available immediately and never re-read.
    def self.parse(source : String, path : String? = nil) : Document
      metadata, offset = read_front_matter(IO::Memory.new(source), path || "<string>")
      new(path, metadata, source.byte_slice(offset.to_i))
    end

    # Reads the Markdown body. File-backed documents read from disk on first
    # access and memoize the result; in-memory documents return the body
    # they were constructed with.
    def body : String
      if body = @body
        body
      else
        file = @path
        raise Error.new("cannot read body: document is not file-backed") if file.nil?
        body = File.open(file) do |io|
          io.seek(@body_offset || 0_i64)
          io.gets_to_end
        end
        @body = body
        body
      end
    end

    # True once a body is available in memory (always true for in-memory
    # documents; false for file-backed documents until `body` is called).
    def body_loaded? : Bool
      !@body.nil?
    end

    # Releases a memoized body so only metadata stays resident. No-op for
    # in-memory documents, whose body has no file to fall back on.
    def unload : Nil
      return if @body_offset.nil?
      @body = nil
    end

    # Loose metadata access mirroring Hash#[]? (nil when the key is absent).
    def [](key : String) : YAML::Any?
      metadata[key]?
    end

    # Typed metadata access, e.g. `doc.get(String, "name")` or
    # `doc.get(Bool, "enabled")`.
    #
    # String and Bool are treated as required: they raise Markdown::Error
    # when the key is absent or its value is not of the requested type.
    # All other overloads (Int64, Float64, Time, Array(YAML::Any),
    # Hash(YAML::Any, YAML::Any)) return nil in those cases.
    def get(type : String.class, key : String) : String
      value = self[key]
      if value.nil?
        raise Error.new("missing required metadata key: '#{key}'")
      end
      value.as_s? || raise Error.new("metadata key '#{key}' is not a string")
    end

    def get(type : Bool.class, key : String) : Bool
      value = self[key]
      if value.nil?
        raise Error.new("missing required metadata key: '#{key}'")
      end
      bool = value.as_bool?
      # Note: `|| raise` cannot be used here because `false` is a legitimate
      # value and would be treated as falsy by the `||` operator.
      raise Error.new("metadata key '#{key}' is not a bool") if bool.nil?
      bool
    end

    def get(type : Int64.class, key : String) : Int64?
      self[key].try(&.as_i64?)
    end

    def get(type : Float64.class, key : String) : Float64?
      self[key].try(&.as_f?)
    end

    def get(type : Time.class, key : String) : Time?
      self[key].try(&.as_time?)
    end

    def get(type : Array(YAML::Any).class, key : String) : Array(YAML::Any)?
      self[key].try(&.as_a?)
    end

    def get(type : Hash(YAML::Any, YAML::Any).class, key : String) : Hash(YAML::Any, YAML::Any)?
      self[key].try(&.as_h?)
    end

    # Serializes the document (front-matter + body) to the given IO.
    def to_s(io : IO) : Nil
      write_front_matter(io)
      body = self.body
      io << "\n" unless body.empty? || body.starts_with?('\n')
      io << body
    end

    # Persists the document. The body is materialized in memory during the
    # save (it is always available: loaded, assigned, or copied from the
    # file), and the saved body is byte-for-byte what was on disk unless a
    # new body was assigned, so metadata-only edits never reformat it.
    # Saves to the document's own path unless another is given.
    def save(path : String? = nil) : Nil
      target = path || @path
      raise Error.new("document has no path to save to") if target.nil?
      # Materialize the body BEFORE opening the target for writing: when the
      # target is the document's own path, opening it for writing would
      # otherwise truncate the very bytes we are about to copy through.
      self.body
      rewrote_own_file = !@body_offset.nil? && target == @path
      File.open(target, "w") do |writer|
        to_s(writer)
      end
      @path = target if @path.nil?
      # Saving over the document's own file can change the front-matter
      # length, making the recorded body offset stale; recompute it so a
      # later unload/body cycle reads the correct slice instead of shifted
      # content.
      if rewrote_own_file
        _, @body_offset = self.class.read_file(target)
      end
    end

    private def write_front_matter(io : IO) : Nil
      io << FRONT_MATTER_DELIMITER << '\n'
      unless metadata.empty?
        yaml = String.build { |buffer| metadata.to_yaml(buffer) }
        yaml = yaml.lstrip
        yaml = yaml[4..].lstrip('\n') if yaml.starts_with?("#{FRONT_MATTER_DELIMITER}\n")
        yaml = yaml.rstrip
        io << yaml << '\n' unless yaml.empty?
      end
      io << FRONT_MATTER_DELIMITER << '\n'
    end

    # Reads a file's front-matter and the byte offset where its body begins.
    def self.read_file(path : String) : {Metadata, Int64}
      File.open(path) do |io|
        read_front_matter(io, path)
      end
    end

    # Reads the opening delimiter, then front-matter lines until the closing
    # delimiter. Returns the parsed metadata and the byte offset within the
    # source where the body begins (immediately after the closing line).
    private def self.read_front_matter(io : IO, source_name : String) : {Metadata, Int64}
      first = io.gets(chomp: false)
      if first.nil? || first.rstrip != FRONT_MATTER_DELIMITER
        raise MissingFrontMatterError.new(
          "no YAML front-matter in '#{source_name}': file must start with '#{FRONT_MATTER_DELIMITER}'"
        )
      end
      consumed = first.bytesize.to_i64
      lines = [] of String
      loop do
        line = io.gets(chomp: false)
        if line.nil?
          raise UnterminatedFrontMatterError.new(
            "unterminated YAML front-matter in '#{source_name}': missing closing '#{FRONT_MATTER_DELIMITER}'"
          )
        end
        consumed += line.bytesize
        break if line.rstrip == FRONT_MATTER_DELIMITER
        lines << line
      end
      {parse_metadata(lines.join, source_name), consumed}
    end

    private def self.parse_metadata(source : String, source_name : String) : Metadata
      if source.strip.empty?
        return {} of String => YAML::Any
      end
      parsed = begin
        YAML.parse(source)
      rescue ex : YAML::ParseException
        raise InvalidMetadataError.new(
          "invalid YAML front-matter in '#{source_name}': #{ex.message}"
        )
      end
      mapping = parsed.as_h?
      if mapping.nil?
        raise InvalidMetadataError.new(
          "invalid YAML front-matter in '#{source_name}': expected a mapping of keys to values"
        )
      end
      metadata = {} of String => YAML::Any
      mapping.each do |key, value|
        key_str = key.as_s?
        if key_str.nil?
          raise InvalidMetadataError.new(
            "invalid YAML front-matter in '#{source_name}': keys must be strings"
          )
        end
        metadata[key_str] = value
      end
      metadata
    end
  end
end
