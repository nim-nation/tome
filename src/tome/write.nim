## tome/write — render a value tree as TOML 1.0.0.
##
## The tree is the source of truth, not the original layout: comments and
## header order are not preserved. Data is. A key whose value is an object
## becomes a `[table]` header; an array whose elements are all objects becomes
## an array of tables (`[[key]]`). An empty object still gets a header.

import std/[result, tables]
import lattice
import tome/error

type
  TomlWriteOptions* = object
    pretty*: bool
      ## Reserved for multi-line arrays/strings. The current writer always
      ## produces valid single-line values.

func defaultTomlWriteOptions*(): TomlWriteOptions =
  TomlWriteOptions(pretty: true)

func isBareKey(s: string): bool =
  if s.len == 0: return false
  for c in s:
    if not ((c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or c == '_' or c == '-'):
      return false
  true

proc addEscaped(s: string; dest: var string) =
  dest.add '"'
  for c in s:
    case c
    of '"': dest.add "\\\""
    of '\\': dest.add "\\\\"
    of '\b': dest.add "\\b"
    of '\t': dest.add "\\t"
    of '\n': dest.add "\\n"
    of '\f': dest.add "\\f"
    of '\r': dest.add "\\r"
    else:
      let v = int(uint8(c))
      if v < 0x20 or v == 0x7F:
        dest.add "\\u00"
        const hex = "0123456789ABCDEF"
        dest.add hex[(v shr 4) and 0xF]
        dest.add hex[v and 0xF]
      else:
        dest.add c
  dest.add '"'

proc addKey(key: string; dest: var string) =
  if isBareKey(key):
    dest.add key
  else:
    addEscaped(key, dest)

proc addFloat(f: float64; dest: var string) =
  if f != f:
    dest.add "nan"
  elif f == Inf:
    dest.add "inf"
  elif f == NegInf:
    dest.add "-inf"
  else:
    let s = $f
    dest.add s
    if not (s.contains('.') or s.contains('e') or s.contains('E')):
      dest.add ".0"

proc scalarText(n: ValueNode; dest: var string): bool =
  ## Write a scalar. Returns false for a container, a null or bytes.
  case kind(n)
  of vkString:
    addEscaped(n.getStr, dest)
  of vkInt:
    dest.add $n.getInt
  of vkFloat:
    addFloat(n.getFloat, dest)
  of vkBool:
    if n.getBool: dest.add "true" else: dest.add "false"
  of vkDateTime:
    dest.add n.getDateTime
  of vkNull, vkBytes, vkObject, vkArray, vkMember:
    return false
  true

proc addInlineValue(n: ValueNode; dest: var string): bool =
  ## TOML value syntax inside an array or an inline table. Objects and arrays
  ## recurse, so arrays of inline tables and nested arrays do not lose data.
  case kind(n)
  of vkObject:
    dest.add '{'
    var first = true
    for m in members(n):
      if not first: dest.add ", "
      first = false
      addKey(m[0], dest)
      dest.add " = "
      if not addInlineValue(m[1], dest): return false
    dest.add '}'
    true
  of vkArray:
    dest.add '['
    var first = true
    for el in elements(n):
      if not first: dest.add ", "
      first = false
      if not addInlineValue(el, dest): return false
    dest.add ']'
    true
  else:
    scalarText(n, dest)

proc isTableArray(n: ValueNode): bool =
  if kind(n) != vkArray: return false
  let els = elements(n)
  if els.len == 0: return false
  for el in els:
    if kind(el) != vkObject: return false
  true

proc emitBody(n: ValueNode; path: seq[string]; dest: var string;
              depth: int): bool =
  # Scalars, arrays of scalars and inline objects first.
  for m in members(n):
    let key = m[0]
    let v = m[1]
    case kind(v)
    of vkObject, vkArray:
      if kind(v) == vkArray and not isTableArray(v):
        addKey(key, dest)
        dest.add " = "
        if not addInlineValue(v, dest): return false
        dest.add '\n'
    else:
      addKey(key, dest)
      dest.add " = "
      if not scalarText(v, dest): return false
      dest.add '\n'
  # Sub-tables.
  for m in members(n):
    let key = m[0]
    let v = m[1]
    if kind(v) == vkObject:
      dest.add '\n'
      dest.add '['
      var first = true
      for part in path:
        if not first: dest.add '.'
        first = false
        addKey(part, dest)
      if path.len > 0: dest.add '.'
      addKey(key, dest)
      dest.add "]\n"
      var childPath = path
      childPath.add key
      if not emitBody(v, childPath, dest, depth + 1): return false
  # Arrays of tables.
  for m in members(n):
    let key = m[0]
    let v = m[1]
    if kind(v) == vkArray and isTableArray(v):
      for el in elements(v):
        dest.add '\n'
        dest.add "[["
        var first = true
        for part in path:
          if not first: dest.add '.'
          first = false
          addKey(part, dest)
        if path.len > 0: dest.add '.'
        addKey(key, dest)
        dest.add "]]\n"
        var childPath = path
        childPath.add key
        if not emitBody(el, childPath, dest, depth + 1): return false
  true

proc renderToml*(n: ValueNode; opts = defaultTomlWriteOptions()): Result[string, TomlError] =
  ## Render one value as a TOML document. The root must be a table; nulls and
  ## byte payloads cannot be represented and are reported as `teCodec`.
  if kind(n) != vkObject:
    return err(tomlError(teCodec, "a TOML document must be a table"))
  var dest = ""
  if not emitBody(n, @[], dest, 0):
    return err(tomlError(teCodec, "value cannot be represented in TOML"))
  result = ok(dest)

proc encodeToml*[T](x: T; opts = defaultTomlWriteOptions()): Result[string, TomlError] =
  ## Encode a Nim value and render it as TOML.
  let v = encode(x)
  renderToml(v, opts)