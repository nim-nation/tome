# tome roadmap

## Near term

- Comment- and layout-preserving edits (Taplo-style), as a separate API. The
  current writer is deliberately data-first.
- Optional pretty output: multi-line arrays and a canonical spacing policy.
- `rename`/`skip` in `deriveToml` once the shared `deriveCodec` supports them.
- Source spans for every value in the public tree, not only line/column via
  line info.

## Later

- TOML 1.1 behind an option (the 1.0.0 gate is complete).
- Incremental re-parse for editors.
- A small CLI wrapper for `check`/`format` built on the package, not a new
  parser.