## tome/error — TOML diagnostics.
##
## Parsing and codec failures are values. The first failure wins; it carries
## the byte offset and, when available, the line/column and the key path.

type
  TomlErrorKind* = enum
    teNone,
    teLex,      ## invalid byte, string, number or comment
    teParse,    ## unexpected token or missing delimiter
    teSemantic, ## duplicate/redefined key, closed inline table, ...
    teLimit,    ## a configured resource limit was exceeded
    teIo,       ## the file could not be read
    teCodec     ## the value tree decoded into the wrong shape

  TomlError* = object
    kind*: TomlErrorKind
    message*: string
    line*: int
    col*: int
    offset*: int
    path*: string

func tomlError*(kind: TomlErrorKind; message: string; line = 0; col = 0;
                offset = 0; path = ""): TomlError =
  TomlError(kind: kind, message: message, line: line, col: col,
            offset: offset, path: path)

func `$`*(e: TomlError): string =
  result = ""
  if e.line > 0:
    result.add $e.line
    if e.col > 0:
      result.add ":"
      result.add $e.col
    result.add ": "
  if e.path.len > 0:
    result.add e.path
    result.add ": "
  result.add e.message