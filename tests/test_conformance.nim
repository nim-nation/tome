import std/[syncio, result, strutils]
import lattice
import tome/parse

proc main() =
  var failures = 0
  var checks = 0
  var manifest = ""
  try:
    manifest = readFile("tests/vendor/toml-test/MANIFEST")
  except:
    echo "cannot read the toml-test manifest"
    quit 1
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
    of Ok(_):
      if kind == "invalid":
        echo "FAIL: accepted invalid ", rel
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