import std/[syncio, assertions, result]
import lattice
import tome

template check(cond: bool; what: string) =
  if not cond:
    echo "FAIL: ", what
    quit 1

let defaults = toml"""
[server]
port = 8080
name = "demo"
"""
check defaults{"server"}{"port"}.getInt == 8080, "toml literal port"
check defaults{"server"}{"name"}.getStr == "demo", "toml literal name"

let embedded = tomlFile("fixtures/embedded.toml")
check embedded{"server"}{"host"}.getStr == "0.0.0.0", "tomlFile host"
check embedded{"features"}{"tls"}.getBool, "tomlFile tls"

type
  Server = object
    host*: string = "127.0.0.1"
    port*: int = 8080
  Config = object
    server*: Server
    debug*: bool = false

case decodeToml[Config]("""
[server]
host = "0.0.0.0"
port = 9000
""")
of Ok(c):
  check c.server.host == "0.0.0.0", "decode host"
  check c.server.port == 9000, "decode port"
  check c.debug == false, "decode default"
of Err(e):
  echo "decode failed: ", $e
  quit 1

case encodeToml(Config(server: Server(host: "h", port: 1), debug: true))
of Ok(text):
  case decodeToml[Config](text)
  of Ok(c):
    check c.server.host == "h", "roundtrip host"
    check c.server.port == 1, "roundtrip port"
    check c.debug, "roundtrip debug"
  of Err(e):
    echo "roundtrip decode failed: ", $e, "\n", text
    quit 1
of Err(e):
  echo "encode failed: ", $e
  quit 1

echo "tome literal/codec ok"

# ── deriveToml ──────────────────────────────────────────────────────────────

type
  Derived = object
    name*: string
    port*: int = 1

deriveToml(Derived)

case decodeToml[Derived](toml"name = 'x'")
of Ok(d):
  check d.name == "x", "derived name"
  check d.port == 1, "derived default"
of Err(e):
  echo "derived decode failed: ", $e
  quit 1

case decodeToml[Derived](toml"port = 2")
of Ok(_):
  echo "FAIL: derived codec accepted missing name"
  quit 1
of Err(e):
  check e.kind == teCodec, "derived missing"

echo "tome derive ok"