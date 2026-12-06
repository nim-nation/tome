# Vendored toml-test fixtures

Source: https://github.com/toml-lang/toml-test (main branch, MIT).
These are a representative TOML 1.0.0 subset kept small for the MVP gate.
The full 1.0.0 file list lives at `tests/files-toml-1.0.0` in that repo; to
extend this directory, copy the `.toml` files and add lines to `MANIFEST`.
The runner checks parse/no-parse only; comparing the expected tagged JSON is
the next step.
