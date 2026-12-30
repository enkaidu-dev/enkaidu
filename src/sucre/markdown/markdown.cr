require "./document"
require "./catalog"

# The Markdown module works with Markdown documents that carry YAML
# front-matter (the format used by agent skills, sub-agent definitions, and
# similar envelope-style files), presenting them as entities whose metadata
# is always in memory while the Markdown body is loaded lazily from disk on
# demand. Future Markdown utilities may live here as well.
#
# The module is agnostic to what a document is for: skills, sub-agents,
# prompts, or anything else, all share the same shape:
#
#   ---
#   key: value
#   ---
#
#   Markdown body...
module Markdown
  alias Metadata = Hash(String, YAML::Any)

  # Base class for all Markdown failures.
  class Error < Exception
  end

  # The document does not start with an opening '---' front-matter delimiter.
  class MissingFrontMatterError < Error
  end

  # An opening delimiter was found but the file ended before the closing one.
  class UnterminatedFrontMatterError < Error
  end

  # The front-matter block exists but its contents are not a valid YAML
  # mapping of string keys to values.
  class InvalidMetadataError < Error
  end
end
