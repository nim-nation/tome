# tome — agent notes

- tome is the TOML front-end. It depends on `lattice` and `std`; never on
  `yurt`, `jot`, HTTP, SQL or DI. `ci/check.sh` enforces it.
- The parser is hand-written for TOML 1.0.0. Do not add a second TOML grammar:
  the NIF plugin imports `tome/parse`, so compile-time and runtime accept the
  same language.
- Public values are `lattice.ValueNode`. Do not expose a parallel TOML tree.
- Headers can reopen and extend tables, so the parser builds a small mutable
  tree first and emits the flat NIF buffer once. The buffer stays append-only.
- Errors are `Result[..., TomlError]`; the first failure wins and carries
  line/column, byte offset and the key path. No exceptions in the public API.
- The writer guarantees data round-trip, not comments, inline-table spelling
  or header order.
- Plugin limits are 256 KiB and 128 nesting levels. Bigger inputs belong to
  `parseTomlFile` at runtime.
- `deriveToml` runs the shared `deriveCodec` NIF plugin. It generates a
  default-aware `decode` overload; `decodeToml` is a template so the overload is
  visible at the call site. `strict` controls required fields; the generic
  `allowMissingKeys` keeps declared defaults in the decoder.
- Run `NIMONY=~/Development/projects/nimony-src/bin/nimony ./ci/check.sh`.