# tome guide

## The recommended configuration pattern

1. Define the configuration as an object. Give every field that has a sensible
   default one; leave truly required fields without a default.
2. Call `deriveToml(Config)` in the module that defines it. This is what makes
   a missing required field an error while a missing defaulted field is fine.
3. Load the file with `decodeTomlFile`. A partial file is valid: defaulted
   fields are filled from the declaration, required fields must be present.
4. Handle the `Result` at the top of the program and exit with the diagnostic.

```toml
# config.toml
debug = true

[server]
host = "0.0.0.0"
port = 9000
```

```nim
import std/syncio
import tome

type
  Server = object
    host*: string = "127.0.0.1"
    port*: int = 8080
  Config = object
    server*: Server
    debug*: bool = false

deriveToml(Config)

case decodeTomlFile[Config]("config.toml")
of Ok(cfg):
  echo cfg.server.host, ":", cfg.server.port, " debug=", cfg.debug
of Err(e):
  echo "configuration error: ", $e
  quit 1
```

`decodeToml` maps `snake_case` keys to `camelCase` fields by default. Use
`CodecOptions(naming: nsExact)` if the file already uses the Nim spelling, or
`nsKebab` for `server-host`.

## Embedded defaults and fixtures

`toml"..."` and `tomlFile("relative/path.toml")` are parsed during the build
and expand to builder calls. Use them for compile-time fixtures and generated
defaults, not for user-editable files:

```nim
let defaults = tomlFile("defaults.toml")
```

The path is relative to the source file containing the template. The file is
tracked with `dependsOn`. The 256 KiB / 128 level limit is deliberate; bigger
files belong to `parseTomlFile` at runtime.

## Errors

`TomlError` carries `kind`, `message`, `line`, `col`, `offset` and `path`.
Log `$e`; it renders as `line:col: path: message`. Do not parse the message to
branch — branch on `kind` (`teLex`, `teParse`, `teSemantic`, `teLimit`,
`teIo`, `teCodec`).

## Writing

`encodeToml` is for generating configuration from a Nim value (migrations,
`init` commands, tests). `renderToml` is for a `ValueNode` you built or parsed.
The writer guarantees data round-trip, not comments or header order.

```nim
case encodeToml(cfg)
of Ok(text): writeFile("config.toml", text)
of Err(e): echo $e
```

Arrays of objects are written as arrays of tables (`[[key]]`); arrays with a
mix of scalars and objects stay inline. Nulls and byte payloads cannot be
represented and return `teCodec`.

## Limits

Defaults: 16 MiB input, 128 nesting levels, 8 MiB per string,
1,000,000 array elements and 100,000 keys per table. All are in `TomlOptions`.
Pass a custom `TomlOptions` to `parseToml`/`parseTomlFile` when a trusted file
needs more.

## What not to do

- Do not use `parseToml` on a string that is actually a path; use
  `parseTomlFile`/`decodeTomlFile`.
- Do not rely on comments or key order surviving a write.
- Do not use the runtime parser for a literal fixed at compile time;
  `toml"..."` is smaller and fails the build earlier.
- Do not parse with a second TOML library and convert; the value model and
  errors are already here.