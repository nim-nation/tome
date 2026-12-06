import std/[syncio, assertions, result]
import lattice
import tome/parse
import tome/options
import tome/error

template check(cond: bool; what: string) =
  if not cond:
    echo "FAIL: ", what
    quit 1

proc mustParse(text: string): ValueNode =
  case parseToml(text)
  of Ok(root): root
  of Err(e):
    echo "parse failed: ", $e
    quit 1

proc mustParseFile(path: string): ValueNode =
  case parseTomlFile(path)
  of Ok(root): root
  of Err(e):
    echo "parse failed: ", $e
    quit 1

let text = """# a comment
title = "TOML Example"
enabled = true
ratio = 0.5
count = 1_000
hex = 0xDEAD_beef
point = { x = 1, y = 2 }
fruit.apple.color = "red"
fruit.apple.taste.sweet = true

[owner]
name = "Tom"
dob = 1979-05-27T07:32:00-08:00

[database]
ports = [ 8000, 8001, 8002 ]
"""

let root = mustParse(text)
check root{"title"}.getStr == "TOML Example", "title"
check root{"enabled"}.getBool, "enabled"
check root{"ratio"}.getFloat == 0.5, "ratio"
check root{"count"}.getInt == 1000, "count"
check root{"hex"}.getInt == 0xDEADBEEF'i64, "hex"
check root{"point"}{"x"}.getInt == 1, "inline x"
check root{"point"}{"y"}.getInt == 2, "inline y"
check root{"fruit"}{"apple"}{"color"}.getStr == "red", "dotted color"
check root{"fruit"}{"apple"}{"taste"}{"sweet"}.getBool, "dotted sweet"
check root{"owner"}{"name"}.getStr == "Tom", "owner name"
check root{"owner"}{"dob"}.kind == vkDateTime, "dob kind"
check root{"owner"}{"dob"}.getDateTime == "1979-05-27T07:32:00-08:00", "dob text"
check root{"database"}{"ports"}.len == 3, "ports"
check at(root{"database"}{"ports"}, 1).getInt == 8001, "ports[1]"
check root{"title"}.line == 2, "line info title"
check root{"owner"}{"name"}.line == 12, "line info owner name"

# Strings: escapes, multiline, literal, line continuation.
let strings = mustParseFile("tests/fixtures/strings.toml")
check strings{"basic"}.getStr == "a\tb\ncA", "basic escapes"
check strings{"multi"}.getStr == "line one\nline twocontinued\n", "multi continuation"
check strings{"literal"}.getStr == "C:\\Users\\nodejs\\templates", "literal"
check strings{"multiLit"}.getStr == "raw \\n stays\n", "multi literal"

# Dates: all four shapes.
let dates = mustParse("""
odt = 1979-05-27T07:32:00Z
ldt = 1979-05-27T07:32:00.999
ld = 1979-05-27
lt = 07:32:00
space = 1979-05-27 07:32:00-07:00
""")
check dates{"odt"}.dateTimeKind == dtOffset, "odt"
check dates{"ldt"}.dateTimeKind == dtLocalDateTime, "ldt"
check dates{"ld"}.dateTimeKind == dtDate, "ld"
check dates{"lt"}.dateTimeKind == dtTime, "lt"
check dates{"space"}.getDateTime == "1979-05-27T07:32:00-07:00", "space datetime"

# Arrays of tables and subtables of the last element.
let tables = mustParse("""
[[products]]
name = "Hammer"
price = 10

[[products]]
name = "Nail"

[products.dimensions]
width = 1
""")
check tables{"products"}.len == 2, "products len"
check at(tables{"products"}, 0){"name"}.getStr == "Hammer", "product 0"
check at(tables{"products"}, 1){"dimensions"}{"width"}.getInt == 1, "product 1 subtable"

# Floats: special values.
let floats = mustParse("""
a = inf
b = -inf
c = nan
d = 1e3
e = -0.0
""")
check floats{"a"}.getFloat == Inf, "inf"
check floats{"b"}.getFloat == NegInf, "neg inf"
check floats{"c"}.getFloat != floats{"c"}.getFloat, "nan"
check floats{"d"}.getFloat == 1000.0, "exponent"

# Invalid documents.
proc mustFail(text, what: string) =
  case parseToml(text)
  of Ok(_):
    echo "FAIL: accepted invalid TOML: ", what
    quit 1
  of Err(_): discard

mustFail("a = 1\na = 2\n", "duplicate key")
mustFail("[a]\n[a]\n", "table twice")
mustFail("[a]\nb = 1\n[a.b]\n", "table over value")
mustFail("a = {b = 1}\n[a]\n", "inline table reopened")
mustFail("a = [1]\n[[a]]\n", "static array as array of tables")
mustFail("a = 01\n", "leading zero")
mustFail("a = 1_\n", "trailing underscore")
mustFail("a = \"bad\\q\"\n", "bad escape")
mustFail("a = 1979-13-01\n", "bad month")
mustFail("a = 1 b = 2\n", "two pairs on a line")
mustFail("a = [1, 2\n", "unclosed array")
mustFail("a = \"\"\"unclosed\n", "unclosed multiline")

# ── Limits ──────────────────────────────────────────────────────────────────

proc mustFailLimits(text, what: string; opts: TomlOptions) =
  case parseToml(text, "", opts)
  of Ok(_):
    echo "FAIL: limit not enforced: ", what
    quit 1
  of Err(e):
    check e.kind == teLimit, what & " kind"

var lim = defaultTomlOptions()
lim.maxBytes = 3
mustFailLimits("a = 1\n", "maxBytes", lim)
lim = defaultTomlOptions()
lim.maxStringLen = 2
mustFailLimits("a = \"hello\"\n", "maxStringLen", lim)
lim = defaultTomlOptions()
lim.maxArrayLen = 1
mustFailLimits("a = [1, 2]\n", "maxArrayLen", lim)
lim = defaultTomlOptions()
lim.maxTableKeys = 1
mustFailLimits("a = 1\nb = 2\n", "maxTableKeys", lim)
lim = defaultTomlOptions()
lim.maxDepth = 1
mustFailLimits("a = { b = { c = 1 } }\n", "maxDepth", lim)

var delComment = "# "
delComment.add char(127)
delComment.add '\n'
mustFail(delComment, "DEL in comment")

# BOM and CRLF.
var bomToml = ""
bomToml.add char(0xEF)
bomToml.add char(0xBB)
bomToml.add char(0xBF)
bomToml.add "a = 1\n"
case parseToml(bomToml)
of Ok(doc):
  check doc{"a"}.getInt == 1, "BOM"
of Err(e):
  echo "BOM failed: ", $e
  quit 1
let crlfToml = mustParse("a = 1\r\nb = 2\r\n")
check crlfToml{"b"}.getInt == 2, "CRLF"
mustFail("a = { b = 1,\n c = 2 }\n", "newline in inline table")

echo "tome parse ok"