module Markdown
  # A collection of documents scanned from a directory, each holding only
  # its metadata until its body is explicitly requested. Malformed files
  # are reported as invalid entries rather than aborting the scan.
  class Catalog
    # One scanned file: either a usable document or the error that prevented
    # one from being created.
    class Entry
      getter path : String
      getter document : Document?
      getter error : Markdown::Error?

      def initialize(@path : String, @document : Document?, @error : Markdown::Error?)
      end

      def valid? : Bool
        !@document.nil?
      end
    end

    getter entries : Array(Entry)

    def initialize(@entries : Array(Entry))
    end

    # All successfully loaded documents, in scan order.
    def documents : Array(Document)
      entries.compact_map(&.document)
    end

    # Scans dir for files matching glob (default: every *.md), loading each
    # file's front-matter only.
    def self.load(dir : String | Path, glob : String = "*.md") : Catalog
      dir_str = dir.to_s
      entries = Dir.glob(File.join(dir_str, glob)).sort.map do |path|
        document = Document.new(path)
        Entry.new(path, document, nil)
      rescue ex : Markdown::Error
        Entry.new(path, nil, ex)
      end
      new(entries)
    end
  end
end
