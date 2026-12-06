import std/[syncio, result, strutils, json, parseutils]
import lattice
import lattice/json
import tome/parse

proc matchTagged(n: ValueNode; j: JsonNode): bool =
  let t = j{"type"}.getStr
  let v = j{"value"}.getStr
  case t
  of "string":
    n.kind == vkString and n.getStr == v
  of "integer":
    n.kind == vkInt and $n.getInt == v
  of "float":
    if n.kind != vkFloat and n.kind != vkInt: return false
    var expected = 0.0
    if parseFloat(v, expected) <= 0: return false
    let actual = n.getFloat
    if expected != expected: actual != actual
    else: actual == expected
  of "bool":
    n.kind == vkBool and $n.getBool == v
  of "datetime", "datetime-local", "date-local", "time-local":
    if n.kind != vkDateTime: return false
    case parseTimestamp(n.getDateTime, tfToml)
    of Ok(a):
      case parseTimestamp(v, tfToml)
      of Ok(b): $a == $b
      of Err(_): false
    of Err(_): false
  else:
    false

proc matchValue(n: ValueNode; j: JsonNode): bool =
  if j.kind == JObject and j{"type"}.kind == JString and j{"value"}.kind == JString:
    return matchTagged(n, j)
  case j.kind
  of JNull:
    n.kind == vkNull
  of JBool:
    n.kind == vkBool and n.getBool == j.getBool
  of JInt:
    n.kind == vkInt and n.getInt == j.getInt
  of JFloat:
    (n.kind == vkFloat or n.kind == vkInt) and n.getFloat == j.getFloat
  of JString:
    n.kind == vkString and n.getStr == j.getStr
  of JArray:
    if n.kind != vkArray or n.len != j.len: return false
    for i in 0..<j.len:
      if not matchValue(at(n, i), j.elem(i)): return false
    true
  of JObject:
    if n.kind != vkObject or n.len != j.len: return false
    for m in members(n):
      if not matchValue(m[1], j{m[0]}): return false
    true

proc readOptional(path: string; text: var string): bool =
  try:
    text = readFile(path)
    result = true
  except:
    result = false

proc main() =
  var manifest = ""
  if not readOptional("tests/vendor/toml-test/MANIFEST", manifest):
    echo "cannot read the toml-test manifest"
    quit 1
  var failures = 0
  var checks = 0
  for line in manifest.splitLines:
    let trimmed = line.strip
    if trimmed.len == 0 or trimmed[0] == '#': continue
    let parts = trimmed.splitWhitespace
    if parts.len < 2: continue
    let kind = parts[0]
    let rel = parts[1]
    let path = "tests/vendor/toml-test/" & rel
    inc checks
    case parseTomlFile(path)
    of Ok(doc):
      if kind == "invalid":
        echo "FAIL: accepted invalid ", rel
        inc failures
      else:
        var expectedText = ""
        if readOptional(path & ".json", expectedText):
          var expected = parseJson(expectedText)
          if not matchValue(doc, expected.root):
            echo "FAIL: value mismatch: ", rel
            inc failures
    of Err(e):
      if kind == "valid":
        echo "FAIL: rejected valid ", rel, ": ", $e
        inc failures
  if failures > 0:
    echo $failures & " of " & $checks & " toml-test fixtures failed"
    quit 1
  echo "tome conformance ok (", checks, " fixtures)"

main()