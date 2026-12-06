## tome/parse — a strict TOML 1.0.0 reader.
##
## The scanner and the table-semantics pass share one cursor. Values are built
## in a small mutable tree first, because TOML headers can reopen and extend
## tables; at the end the tree is emitted once into a `lattice.ValueNode`.
## That keeps the NIF buffer append-only (its real invariant) without losing
## the ability to reject a redefined table before any emission happens.
##
## Errors are values and the first one wins: `TomlError` carries a message, a
## byte offset, line/column and the key path. No exceptions cross the API.

when defined(nimony):
  {.feature: "lenientnils".}

import std/[result, tables, parseutils, unicode, syncio, assertions]
import lattice
import tome/error
import tome/options

type
  NodeKind = enum
    nkString, nkInt, nkFloat, nkBool, nkDate, nkArray, nkTable

  TomlNode = ref object
    line, col: int
    case kind: NodeKind
    of nkString:
      s: string
    of nkInt:
      i: int64
    of nkFloat:
      f: float64
    of nkBool:
      b: bool
    of nkDate:
      dt: Timestamp
    of nkArray:
      items: seq[TomlNode]
      tableArray: bool
    of nkTable:
      values: Table[string, TomlNode]
      order: seq[string]
      inline: bool      # closed inline table
      explicit: bool    # defined by a `[table]` header
      implicit: bool    # created as an intermediate table by a header
      dotted: bool      # created by a dotted key (cannot be a header)

  Parser = object
    s: string
    i: int
    line: int
    col: int
    depth: int
    path: string
    opts: TomlOptions
    root: TomlNode
    current: TomlNode
    err: TomlError

# ── Small helpers ──────────────────────────────────────────────────────────

func isDigit(c: char): bool {.inline.} = c >= '0' and c <= '9'

func isBareKeyChar(c: char): bool {.inline.} =
  (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
  (c >= '0' and c <= '9') or c == '_' or c == '-'

func isBareDelimiter(c: char): bool {.inline.} =
  c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == ',' or
  c == ']' or c == '}' or c == '#'

func atEnd(p: Parser): bool {.inline.} = p.i >= p.s.len

func peek(p: Parser): char {.inline.} =
  if p.i < p.s.len: p.s[p.i] else: '\0'

func peekAt(p: Parser; offset: int): char {.inline.} =
  if p.i + offset < p.s.len: p.s[p.i + offset] else: '\0'

proc advance(p: var Parser) =
  if p.i < p.s.len:
    if p.s[p.i] == '\n':
      inc p.line
      p.col = 1
    else:
      inc p.col
    inc p.i

proc advanceN(p: var Parser; n: int) =
  var k = n
  while k > 0:
    advance p
    dec k

proc sliceFrom(s: string; start: int): string =
  result = ""
  var i = start
  while i < s.len:
    result.add s[i]
    inc i

func joinPath(parts: openArray[string]): string =
  result = ""
  for i in 0..<parts.len:
    if i > 0: result.add '.'
    result.add parts[i]

proc fail(p: var Parser; kind: TomlErrorKind; msg: string;
          line = -1; col = -1) =
  if p.err.kind != teNone: return
  p.err = TomlError(kind: kind, message: msg,
                    line: (if line >= 0: line else: p.line),
                    col: (if col >= 0: col else: p.col),
                    offset: p.i, path: p.path)

func hasErr(p: Parser): bool {.inline.} = p.err.kind != teNone

# ── Whitespace and comments ─────────────────────────────────────────────────

proc skipSpaces(p: var Parser) =
  while p.i < p.s.len and (p.s[p.i] == ' ' or p.s[p.i] == '\t'):
    advance p

proc skipComment(p: var Parser) =
  if p.peek != '#': return
  advance p
  while p.i < p.s.len and p.s[p.i] != '\n' and p.s[p.i] != '\r':
    let c = p.s[p.i]
    let v = uint8(c)
    if (v < 0x20 and c != '\t') or v == 0x7F:
      fail(p, teLex, "control character in comment")
      return
    advance p

proc consumeNewline(p: var Parser): bool =
  if p.peek == '\n':
    advance p
    return true
  if p.peek == '\r':
    if p.peekAt(1) == '\n':
      advance p
      advance p
      return true
    fail(p, teLex, "bare carriage return is not a TOML newline")
    return false
  false

proc skipBlank(p: var Parser) =
  while p.i < p.s.len:
    skipSpaces p
    if p.peek == '#': skipComment p
    if p.peek == '\n' or p.peek == '\r':
      if not consumeNewline(p): return
    else:
      return

proc requireLineEnd(p: var Parser; what: string) =
  skipSpaces p
  if p.peek == '#': skipComment p
  if p.i >= p.s.len: return
  if p.peek == '\n' or p.peek == '\r':
    discard consumeNewline(p)
  else:
    fail(p, teParse, "expected a newline after " & what)

# ── Strings ────────────────────────────────────────────────────────────────

func hexValue(c: char): int =
  ## toml-test accepts both cases in escape sequences, and so do we.
  if c >= '0' and c <= '9': ord(c) - ord('0')
  elif c >= 'A' and c <= 'F': ord(c) - ord('A') + 10
  elif c >= 'a' and c <= 'f': ord(c) - ord('a') + 10
  else: -1

func numberHexValue(c: char): int =
  ## Numeric hex literals are case-insensitive.
  if c >= '0' and c <= '9': ord(c) - ord('0')
  elif c >= 'A' and c <= 'F': ord(c) - ord('A') + 10
  elif c >= 'a' and c <= 'f': ord(c) - ord('a') + 10
  else: -1

proc parseEscape(p: var Parser; multiline: bool): string =
  ## `p` points at the backslash.
  advance p
  if p.i >= p.s.len:
    fail(p, teLex, "unterminated escape")
    return ""
  if multiline:
    # A backslash followed by optional horizontal whitespace and a newline
    # trims the newline and every following whitespace/newline.
    var j = p.i
    while j < p.s.len and (p.s[j] == ' ' or p.s[j] == '\t'): inc j
    if j < p.s.len and (p.s[j] == '\n' or (p.s[j] == '\r' and j + 1 < p.s.len and p.s[j+1] == '\n')):
      while p.i < j: advance p
      discard consumeNewline(p)
      while p.i < p.s.len:
        if p.s[p.i] == ' ' or p.s[p.i] == '\t':
          advance p
        elif p.s[p.i] == '\n' or p.s[p.i] == '\r':
          discard consumeNewline(p)
        else:
          break
      return ""
  let c = p.peek
  case c
  of '"':
    advance p
    result = "\""
  of '\\':
    advance p
    result = "\\"
  of 'b':
    advance p
    result = "\b"
  of 't':
    advance p
    result = "\t"
  of 'n':
    advance p
    result = "\n"
  of 'f':
    advance p
    result = "\f"
  of 'r':
    advance p
    result = "\r"
  of 'u', 'U':
    let count = if c == 'u': 4 else: 8
    advance p
    var cp = 0
    for _ in 0..<count:
      let h = hexValue(p.peek)
      if h < 0:
        fail(p, teLex, "invalid Unicode escape")
        return ""
      cp = cp * 16 + h
      advance p
    if cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF):
      fail(p, teLex, "Unicode escape is not a scalar value")
      return ""
    result = Rune(cp).toUTF8
  else:
    fail(p, teLex, "invalid escape sequence")
    result = ""

proc parseBasicString(p: var Parser; multiline: bool): string =
  result = ""
  if multiline:
    advance p
    advance p
    advance p
    if p.peek == '\n' or p.peek == '\r':
      if not consumeNewline(p): return
  else:
    advance p
  while p.i < p.s.len:
    if result.len > p.opts.maxStringLen:
      fail(p, teLimit, "string is too long")
      return
    let c = p.peek
    if c == '"':
      if multiline:
        var run = 0
        while p.peekAt(run) == '"': inc run
        if run >= 3:
          if run > 5:
            fail(p, teLex, "too many quotes at the end of a multi-line string")
            return
          for _ in 0..<run - 3: result.add '"'
          advanceN(p, run)
          return
        for _ in 0..<run: result.add '"'
        advanceN(p, run)
      else:
        advance p
        return
    elif c == '\\':
      if multiline:
        let start = p.i
        result.add parseEscape(p, true)
        if p.i == start:
          # The escape failed; keep the cursor stable for the diagnostic.
          return
      else:
        result.add parseEscape(p, false)
        if hasErr(p): return
    elif c == '\n' or c == '\r':
      if not multiline:
        fail(p, teLex, "newline in a single-line basic string")
        return
      if p.peek == '\r':
        if p.peekAt(1) != '\n':
          fail(p, teLex, "bare carriage return in string")
          return
        advance p
      advance p
      result.add '\n'
    else:
      let v = int(uint8(c))
      if v < 0x20 and c != '\t':
        fail(p, teLex, "control character in a basic string")
        return
      if v == 0x7F:
        fail(p, teLex, "DEL character in a basic string")
        return
      result.add c
      advance p
  fail(p, teLex, "unterminated basic string")

proc parseLiteralString(p: var Parser; multiline: bool): string =
  result = ""
  if multiline:
    advance p
    advance p
    advance p
    if p.peek == '\n' or p.peek == '\r':
      if not consumeNewline(p): return
  else:
    advance p
  while p.i < p.s.len:
    if result.len > p.opts.maxStringLen:
      fail(p, teLimit, "string is too long")
      return
    let c = p.peek
    if c == '\'':
      if multiline:
        var run = 0
        while p.peekAt(run) == '\'': inc run
        if run >= 3:
          if run > 5:
            fail(p, teLex, "too many quotes at the end of a multi-line literal string")
            return
          for _ in 0..<run - 3: result.add '\''
          advanceN(p, run)
          return
        for _ in 0..<run: result.add '\''
        advanceN(p, run)
      else:
        advance p
        return
    elif c == '\n' or c == '\r':
      if not multiline:
        fail(p, teLex, "newline in a single-line literal string")
        return
      if p.peek == '\r':
        if p.peekAt(1) != '\n':
          fail(p, teLex, "bare carriage return in literal string")
          return
        advance p
      advance p
      result.add '\n'
    else:
      let v = int(uint8(c))
      if v < 0x20 and c != '\t':
        fail(p, teLex, "control character in a literal string")
        return
      if v == 0x7F:
        fail(p, teLex, "DEL character in a literal string")
        return
      result.add c
      advance p
  fail(p, teLex, "unterminated literal string")

# ── Table helpers ──────────────────────────────────────────────────────────

proc newTable(line, col: int): TomlNode =
  TomlNode(kind: nkTable, line: line, col: col,
           values: initTable[string, TomlNode](), order: @[],
           inline: false, explicit: false, implicit: false, dotted: false)

proc newArrayNode(line, col: int): TomlNode =
  TomlNode(kind: nkArray, line: line, col: col, items: @[], tableArray: false)

proc tableSet(t: TomlNode; key: string; v: TomlNode) =
  if not t.values.hasKey(key):
    t.order.add key
  t.values[key] = v

func tableGet(t: TomlNode; key: string): TomlNode =
  if t.values.hasKey(key): t.values.getOrDefault(key) else: nil

proc duplicate(p: var Parser; key: string; line, col: int) =
  fail(p, teSemantic, "duplicate key: " & key, line, col)

# ── Keys ───────────────────────────────────────────────────────────────────

proc parseSimpleKey(p: var Parser): string =
  skipSpaces p
  if p.peek == '"':
    if p.peekAt(1) == '"' and p.peekAt(2) == '"':
      fail(p, teLex, "a multi-line string cannot be a key")
      return ""
    return parseBasicString(p, false)
  if p.peek == '\'':
    if p.peekAt(1) == '\'' and p.peekAt(2) == '\'':
      fail(p, teLex, "a multi-line string cannot be a key")
      return ""
    return parseLiteralString(p, false)
  result = ""
  while p.i < p.s.len and isBareKeyChar(p.peek):
    result.add p.peek
    advance p
  if result.len == 0:
    fail(p, teParse, "expected a key")

proc parseKeyPath(p: var Parser): seq[string] =
  result = @[]
  while p.err.kind == teNone:
    let key = parseSimpleKey(p)
    if p.err.kind != teNone: return
    result.add key
    skipSpaces p
    if p.peek != '.': return
    advance p
    skipSpaces p
    if p.peek == ']' or p.peek == '=' or p.i >= p.s.len or
       p.peek == '\n' or p.peek == '\r':
      fail(p, teParse, "expected a key after '.'")
      return

# ── Numbers and dates ──────────────────────────────────────────────────────

func scanDecInt(s: string; start: int): int =
  ## Index just past a decimal integer body, or -1.
  var i = start
  if i >= s.len or not isDigit(s[i]): return -1
  if s[i] == '0':
    inc i
    if i < s.len and s[i] == '_': return -1
    return i
  inc i
  var prevDigit = true
  while i < s.len:
    if s[i] == '_':
      if not prevDigit or i + 1 >= s.len or not isDigit(s[i+1]): return -1
      prevDigit = false
      inc i
    elif isDigit(s[i]):
      prevDigit = true
      inc i
    else:
      break
  i

func scanPrefixed(s: string; prefix: char): int =
  ## Index just past `0x`/`0o`/`0b` + digits, or -1.
  if s.len < 3 or s[0] != '0' or s[1] != prefix: return -1
  var i = 2
  var count = 0
  var prevDigit = false
  while i < s.len:
    let c = s[i]
    let ok =
      if prefix == 'x': numberHexValue(c) >= 0
      elif prefix == 'o': c >= '0' and c <= '7'
      else: c == '0' or c == '1'
    if ok:
      prevDigit = true
      inc count
      inc i
    elif c == '_':
      if not prevDigit or i + 1 >= s.len: return -1
      prevDigit = false
      inc i
    else:
      break
  if count == 0 or not prevDigit: -1 else: i

func validIntToken(s: string): bool =
  if s.len == 0: return false
  var i = 0
  var signed = false
  if s[0] == '+' or s[0] == '-':
    signed = true
    inc i
  if i + 1 < s.len and s[i] == '0' and (s[i+1] == 'x' or s[i+1] == 'o' or s[i+1] == 'b'):
    if signed: return false
    let stopAt = scanPrefixed(s, s[i+1])
    return stopAt == s.len
  let stopAt = scanDecInt(s, i)
  stopAt == s.len

func scanExp(s: string; start: int): int =
  var i = start
  if i >= s.len or (s[i] != 'e' and s[i] != 'E'): return -1
  inc i
  if i < s.len and (s[i] == '+' or s[i] == '-'): inc i
  if i >= s.len or not isDigit(s[i]): return -1
  inc i
  var prevDigit = true
  while i < s.len:
    if s[i] == '_':
      if not prevDigit or i + 1 >= s.len or not isDigit(s[i+1]): return -1
      prevDigit = false
      inc i
    elif isDigit(s[i]):
      prevDigit = true
      inc i
    else:
      break
  i

func validFloatToken(s: string): bool =
  if s.len == 0: return false
  var i = 0
  if s[0] == '+' or s[0] == '-': inc i
  let intEnd = scanDecInt(s, i)
  if intEnd < 0: return false
  i = intEnd
  var hasFrac = false
  if i < s.len and s[i] == '.':
    hasFrac = true
    inc i
    if i >= s.len or not isDigit(s[i]): return false
    inc i
    var prevDigit = true
    while i < s.len:
      if s[i] == '_':
        if not prevDigit or i + 1 >= s.len or not isDigit(s[i+1]): return false
        prevDigit = false
        inc i
      elif isDigit(s[i]):
        prevDigit = true
        inc i
      else:
        break
  if i < s.len and (s[i] == 'e' or s[i] == 'E'):
    let e = scanExp(s, i)
    if e < 0: return false
    return e == s.len
  hasFrac and i == s.len

func specialFloat(s: string; f: var float64): bool =
  case s
  of "inf", "+inf": f = Inf; true
  of "-inf": f = NegInf; true
  of "nan", "+nan", "-nan": f = NaN; true
  else: false

proc parseIntToken(p: var Parser; token: string; line, col: int): TomlNode =
  var clean = ""
  for c in token:
    if c != '_': clean.add c
  if clean.len > 1 and clean[0] == '0' and clean[1] in {'x', 'o', 'b'}:
    let base =
      if clean[1] == 'x': 16'u64
      elif clean[1] == 'o': 8'u64
      else: 2'u64
    var v: uint64 = 0
    for i in 2..<clean.len:
      let c = clean[i]
      let d =
        if c >= '0' and c <= '9': uint64(ord(c) - ord('0'))
        elif c >= 'A' and c <= 'F': uint64(ord(c) - ord('A') + 10)
        elif c >= 'a' and c <= 'f': uint64(ord(c) - ord('a') + 10)
        else: uint64(high(int))
      if d >= base or v > (uint64(high(int64)) - d) div base:
        fail(p, teLex, "integer out of range", line, col)
        return nil
      v = v * base + d
    return TomlNode(kind: nkInt, i: int64(v), line: line, col: col)
  var v: BiggestInt = 0
  let n = parseBiggestInt(clean, v)
  if n <= 0:
    fail(p, teLex, "integer out of range", line, col)
    return nil
  TomlNode(kind: nkInt, i: int64(v), line: line, col: col)

proc parseFloatToken(p: var Parser; token: string; line, col: int): TomlNode =
  var f = 0.0
  if specialFloat(token, f):
    return TomlNode(kind: nkFloat, f: f, line: line, col: col)
  var clean = ""
  for c in token:
    if c != '_': clean.add c
  var v = 0.0
  let n = parseFloat(clean, v)
  if n <= 0:
    fail(p, teLex, "invalid float", line, col)
    return nil
  TomlNode(kind: nkFloat, f: v, line: line, col: col)

proc parseBareValue(p: var Parser): TomlNode =
  let line = p.line
  let col = p.col
  let start = p.i
  let looksDate =
    p.i + 10 <= p.s.len and
    p.s[p.i] >= '0' and p.s[p.i] <= '9' and
    p.s[p.i+1] >= '0' and p.s[p.i+1] <= '9' and
    p.s[p.i+2] >= '0' and p.s[p.i+2] <= '9' and
    p.s[p.i+3] >= '0' and p.s[p.i+3] <= '9' and
    p.s[p.i+4] == '-' and
    p.s[p.i+5] >= '0' and p.s[p.i+5] <= '9' and
    p.s[p.i+6] >= '0' and p.s[p.i+6] <= '9' and
    p.s[p.i+7] == '-' and
    p.s[p.i+8] >= '0' and p.s[p.i+8] <= '9' and
    p.s[p.i+9] >= '0' and p.s[p.i+9] <= '9'
  let looksTime =
    p.i + 8 <= p.s.len and
    p.s[p.i] >= '0' and p.s[p.i] <= '9' and
    p.s[p.i+1] >= '0' and p.s[p.i+1] <= '9' and
    p.s[p.i+2] == ':' and
    p.s[p.i+3] >= '0' and p.s[p.i+3] <= '9' and
    p.s[p.i+4] >= '0' and p.s[p.i+4] <= '9' and
    p.s[p.i+5] == ':' and
    p.s[p.i+6] >= '0' and p.s[p.i+6] <= '9' and
    p.s[p.i+7] >= '0' and p.s[p.i+7] <= '9'
  if looksDate or looksTime:
    let rest = sliceFrom(p.s, p.i)
    case parseTimestampPrefix(rest, tfToml)
    of Ok(pair):
      let ts = pair[0]
      let used = pair[1]
      let after = p.i + used
      if after < p.s.len and not isBareDelimiter(p.s[after]):
        fail(p, teLex, "invalid date/time literal", line, col)
        return nil
      advanceN(p, used)
      return TomlNode(kind: nkDate, dt: ts, line: line, col: col)
    of Err(e):
      fail(p, teLex, e.message, line, col)
      return nil
  while p.i < p.s.len and not isBareDelimiter(p.peek):
    advance p
  if p.i == start:
    fail(p, teParse, "expected a value")
    return nil
  let token = p.s[start..<p.i]
  if token == "true" or token == "false":
    return TomlNode(kind: nkBool, b: token == "true", line: line, col: col)
  var special = 0.0
  if specialFloat(token, special) or validFloatToken(token):
    return parseFloatToken(p, token, line, col)
  if validIntToken(token):
    return parseIntToken(p, token, line, col)
  fail(p, teLex, "invalid value: " & token, line, col)
  nil

# ── Values ─────────────────────────────────────────────────────────────────

proc parseValue(p: var Parser): TomlNode

proc parseArray(p: var Parser): TomlNode =
  result = nil
  let line = p.line
  let col = p.col
  if p.depth >= p.opts.maxDepth:
    fail(p, teLimit, "array nesting is too deep", line, col)
    return nil
  inc p.depth
  advance p # [
  var arr = newArrayNode(line, col)
  while p.err.kind == teNone:
    skipBlank p
    if p.peek == ']':
      advance p
      dec p.depth
      return arr
    let v = parseValue(p)
    if p.err.kind != teNone:
      dec p.depth
      return nil
    arr.items.add v
    if arr.items.len > p.opts.maxArrayLen:
      fail(p, teLimit, "array has too many elements")
      dec p.depth
      return nil
    skipBlank p
    if p.peek == ',':
      advance p
    elif p.peek == ']':
      advance p
      dec p.depth
      return arr
    else:
      fail(p, teParse, "expected ',' or ']' in array")
      dec p.depth
      return nil

proc insertInline(tbl: TomlNode; path: seq[string]; v: TomlNode;
                  p: var Parser) =
  var cur = tbl
  for i in 0..<path.len - 1:
    let key = path[i]
    let existing = tableGet(cur, key)
    if existing == nil:
      if cur.order.len >= p.opts.maxTableKeys:
        fail(p, teLimit, "table has too many keys")
        return
      let nt = newTable(p.line, p.col)
      nt.inline = true
      nt.dotted = true
      tableSet(cur, key, nt)
      cur = nt
    elif existing.kind == nkTable and existing.inline and existing.dotted:
      cur = existing
    else:
      fail(p, teSemantic, "cannot extend inline table key: " & key)
      return
  let last = path[path.len - 1]
  if cur.values.hasKey(last):
    duplicate(p, last, p.line, p.col)
    return
  if cur.order.len >= p.opts.maxTableKeys:
    fail(p, teLimit, "table has too many keys")
    return
  tableSet(cur, last, v)

proc parseInlineTable(p: var Parser): TomlNode =
  let line = p.line
  let col = p.col
  if p.depth >= p.opts.maxDepth:
    fail(p, teLimit, "inline table nesting is too deep", line, col)
    return nil
  inc p.depth
  advance p # {
  var tbl = newTable(line, col)
  tbl.inline = true
  skipSpaces p
  if p.peek == '}':
    advance p
    dec p.depth
    return tbl
  while p.err.kind == teNone:
    let path = parseKeyPath(p)
    if p.err.kind != teNone: break
    skipSpaces p
    if p.peek != '=':
      fail(p, teParse, "expected '=' in inline table")
      break
    advance p
    skipSpaces p
    if p.peek == '\n' or p.peek == '\r':
      fail(p, teParse, "newline inside an inline table")
      break
    let v = parseValue(p)
    if p.err.kind != teNone: break
    insertInline(tbl, path, v, p)
    if p.err.kind != teNone: break
    skipSpaces p
    if p.peek == ',':
      advance p
      skipSpaces p
      if p.peek == '}':
        fail(p, teParse, "trailing comma in an inline table")
        break
    elif p.peek == '}':
      advance p
      dec p.depth
      return tbl
    else:
      fail(p, teParse, "expected ',' or '}' in inline table")
      break
  dec p.depth
  nil

proc parseValue(p: var Parser): TomlNode =
  skipSpaces p
  if p.i >= p.s.len or p.peek == '\n' or p.peek == '\r' or p.peek == '#':
    fail(p, teParse, "expected a value")
    return nil
  let line = p.line
  let col = p.col
  if p.peek == '"':
    if p.peekAt(1) == '"' and p.peekAt(2) == '"':
      let s = parseBasicString(p, true)
      if p.err.kind != teNone: return nil
      return TomlNode(kind: nkString, s: s, line: line, col: col)
    let s = parseBasicString(p, false)
    if p.err.kind != teNone: return nil
    return TomlNode(kind: nkString, s: s, line: line, col: col)
  if p.peek == '\'':
    if p.peekAt(1) == '\'' and p.peekAt(2) == '\'':
      let s = parseLiteralString(p, true)
      if p.err.kind != teNone: return nil
      return TomlNode(kind: nkString, s: s, line: line, col: col)
    let s = parseLiteralString(p, false)
    if p.err.kind != teNone: return nil
    return TomlNode(kind: nkString, s: s, line: line, col: col)
  if p.peek == '[':
    return parseArray(p)
  if p.peek == '{':
    return parseInlineTable(p)
  parseBareValue(p)

# ── Key/value insertion ────────────────────────────────────────────────────

proc getOrCreateDottedTable(p: var Parser; cur: TomlNode; key: string;
                            line, col: int): TomlNode =
  let existing = tableGet(cur, key)
  if existing == nil:
    if cur.order.len >= p.opts.maxTableKeys:
      fail(p, teLimit, "table has too many keys", line, col)
      return nil
    let nt = newTable(line, col)
    nt.dotted = true
    tableSet(cur, key, nt)
    return nt
  if existing.kind == nkTable:
    if existing.inline:
      fail(p, teSemantic, "cannot extend inline table: " & key, line, col)
      return nil
    if not existing.dotted:
      fail(p, teSemantic,
           "cannot use dotted keys to extend a table defined elsewhere: " & key,
           line, col)
      return nil
    return existing
  fail(p, teSemantic, "key is not a table: " & key, line, col)
  nil

proc insertKeyValue(p: var Parser; path: seq[string]; v: TomlNode) =
  var cur = p.current
  for i in 0..<path.len - 1:
    cur = getOrCreateDottedTable(p, cur, path[i], v.line, v.col)
    if cur == nil: return
  let last = path[path.len - 1]
  if cur.values.hasKey(last):
    duplicate(p, last, v.line, v.col)
    return
  if cur.order.len >= p.opts.maxTableKeys:
    fail(p, teLimit, "table has too many keys")
    return
  tableSet(cur, last, v)

proc parseKeyValue(p: var Parser) =
  let line = p.line
  let col = p.col
  let path = parseKeyPath(p)
  if p.err.kind != teNone: return
  p.path = joinPath(path)
  skipSpaces p
  if p.peek != '=':
    fail(p, teParse, "expected '=' after the key", line, col)
    return
  advance p
  skipSpaces p
  if p.peek == '\n' or p.peek == '\r' or p.i >= p.s.len:
    fail(p, teParse, "expected a value after '='")
    return
  let v = parseValue(p)
  if p.err.kind != teNone: return
  insertKeyValue(p, path, v)
  if p.err.kind != teNone: return
  requireLineEnd(p, "a key/value pair")

# ── Headers ────────────────────────────────────────────────────────────────

proc enterTable(p: var Parser; path: seq[string]; isArray: bool) =
  var cur = p.root
  for i in 0..<path.len - 1:
    let key = path[i]
    let existing = tableGet(cur, key)
    if existing == nil:
      if cur.order.len >= p.opts.maxTableKeys:
        fail(p, teLimit, "table has too many keys")
        return
      let nt = newTable(p.line, p.col)
      nt.implicit = true
      tableSet(cur, key, nt)
      cur = nt
    elif existing.kind == nkTable:
      if existing.inline:
        fail(p, teSemantic, "cannot extend inline table: " & key)
        return
      cur = existing
    elif existing.kind == nkArray and existing.tableArray:
      if existing.items.len == 0:
        fail(p, teSemantic, "empty array of tables: " & key)
        return
      let last = existing.items[existing.items.len - 1]
      if last.kind != nkTable:
        fail(p, teSemantic, "array element is not a table: " & key)
        return
      cur = last
    else:
      fail(p, teSemantic, "key is not a table: " & key)
      return
  let last = path[path.len - 1]
  let existing = tableGet(cur, last)
  if isArray:
    if existing == nil:
      if cur.order.len >= p.opts.maxTableKeys:
        fail(p, teLimit, "table has too many keys")
        return
      let arr = newArrayNode(p.line, p.col)
      arr.tableArray = true
      tableSet(cur, last, arr)
      let elem = newTable(p.line, p.col)
      elem.implicit = true
      arr.items.add elem
      p.current = elem
      return
    if existing.kind == nkArray and existing.tableArray:
      let elem = newTable(p.line, p.col)
      elem.implicit = true
      existing.items.add elem
      p.current = elem
      return
    fail(p, teSemantic, "cannot redefine as an array of tables: " & last)
    return
  if existing == nil:
    if cur.order.len >= p.opts.maxTableKeys:
      fail(p, teLimit, "table has too many keys")
      return
    let nt = newTable(p.line, p.col)
    nt.explicit = true
    tableSet(cur, last, nt)
    p.current = nt
    return
  if existing.kind != nkTable:
    fail(p, teSemantic, "table name conflicts with a value: " & last)
    return
  if existing.inline:
    fail(p, teSemantic, "cannot redefine an inline table: " & last)
    return
  if existing.explicit:
    fail(p, teSemantic, "table defined twice: " & last)
    return
  if existing.dotted:
    fail(p, teSemantic, "table defined by a dotted key: " & last)
    return
  existing.explicit = true
  p.current = existing

proc parseHeader(p: var Parser) =
  let line = p.line
  let col = p.col
  let isArray = p.peekAt(1) == '['
  advance p
  if isArray: advance p
  skipSpaces p
  let path = parseKeyPath(p)
  if p.err.kind != teNone: return
  p.path = joinPath(path)
  skipSpaces p
  if isArray:
    if p.peek != ']' or p.peekAt(1) != ']':
      fail(p, teParse, "expected ']]' after the table key", line, col)
      return
    advance p
    advance p
  else:
    if p.peek != ']':
      fail(p, teParse, "expected ']' after the table key", line, col)
      return
    advance p
  requireLineEnd(p, "a table header")
  if p.err.kind != teNone: return
  enterTable(p, path, isArray)

# ── Document and emission ──────────────────────────────────────────────────

proc parseDocument(p: var Parser) =
  while p.err.kind == teNone and p.i < p.s.len:
    skipBlank p
    if p.i >= p.s.len: break
    if p.peek == '[':
      parseHeader p
    else:
      parseKeyValue p

proc emitNode(b: ValueBuilder; n: TomlNode) =
  case n.kind
  of nkString:
    b.put(n.s, n.line, n.col)
  of nkInt:
    b.put(n.i, n.line, n.col)
  of nkFloat:
    b.put(n.f, n.line, n.col)
  of nkBool:
    b.put(n.b, n.line, n.col)
  of nkDate:
    b.putDateTime(timestampToDateTimeKind(n.dt.kind), $n.dt, n.line, n.col)
  of nkArray:
    b.arrayStart(n.line, n.col)
    var elIndex = 0
    while elIndex < n.items.len:
      emitNode(b, n.items[elIndex])
      inc elIndex
    b.arrayEnd()
  of nkTable:
    b.objectStart(n.line, n.col)
    var keyIndex = 0
    while keyIndex < n.order.len:
      let key = n.order[keyIndex]
      let v = n.values.getOrDefault(key)
      b.keyStart(key, v.line, v.col)
      emitNode(b, v)
      b.keyEnd()
      inc keyIndex
    b.objectEnd()

proc parseToml*(text: string; filename = "";
                opts = defaultTomlOptions()): Result[ValueNode, TomlError] =
  ## Parse one TOML 1.0.0 document. The returned cursor owns its flat buffer,
  ## so it stays valid after the parser is gone.
  if text.len > opts.maxBytes:
    return err(tomlError(teLimit, "input is larger than maxBytes (" &
                        $opts.maxBytes & " bytes)", offset = opts.maxBytes))
  let bad = validateUtf8(text)
  if bad >= 0:
    return err(tomlError(teLex, "invalid UTF-8", offset = bad))
  var p = Parser(s: text, i: 0, line: 1, col: 1, depth: 0, path: "",
                 opts: opts, root: nil, current: nil, err: TomlError())
  # A UTF-8 BOM is tolerated at the very start.
  if text.len >= 3 and uint8(text[0]) == 0xEF and uint8(text[1]) == 0xBB and
     uint8(text[2]) == 0xBF:
    p.i = 3
  p.root = newTable(1, 1)
  p.current = p.root
  parseDocument p
  if p.err.kind != teNone:
    return err(p.err)
  let b = initValueBuilder(opts.maxDepth, filename, opts.keepLineInfo)
  emitNode(b, p.root)
  result = ok(b.finish())

proc parseTomlFile*(path: string;
                    opts = defaultTomlOptions()): Result[ValueNode, TomlError] =
  ## Read and parse a TOML file. IO errors are `teIo`, never exceptions.
  var text = ""
  try:
    text = readFile(path)
  except:
    return err(tomlError(teIo, "cannot read " & path))
  parseToml(text, path, opts)