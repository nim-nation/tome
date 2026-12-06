## tome/options — resource limits and diagnostic knobs.
##
## The defaults are sized for configuration files, not data dumps: generous
## enough for a real app, small enough that a hostile file cannot exhaust the
## process. Every field is a hard ceiling; the parser reports \`teLimit\`.

type
  TomlOptions* = object
    maxBytes*: int
    maxDepth*: int
    maxStringLen*: int
    maxArrayLen*: int
    maxTableKeys*: int
    keepLineInfo*: bool
      ## Attach source positions to every value. Codec errors then carry a
      ## usable line/column; the cost is one suffix token per node.

func defaultTomlOptions*(): TomlOptions =
  TomlOptions(
    maxBytes: 16 * 1024 * 1024,
    maxDepth: 128,
    maxStringLen: 8 * 1024 * 1024,
    maxArrayLen: 1_000_000,
    maxTableKeys: 100_000,
    keepLineInfo: true
  )