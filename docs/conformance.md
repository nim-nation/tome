# tome conformance

## Covered by the unit suite

\`tests/test_parse.nim\` exercises the TOML 1.0.0 matrix: bare/quoted/dotted
keys, standard and inline tables, arrays of tables, all string styles and
escapes, integer bases and underscores, floats and special values, all four
temporal forms, comments, CRLF, a BOM, line info, and the semantic error cases
(duplicate keys, redefined tables, closed inline tables, static arrays used as
arrays of tables, value/table conflicts, invalid dates/numbers/escapes).

\`tests/test_write.nim\` covers render/reparse structural equality, arrays of
tables, nested headers, typed encode/decode round-trips and the unsupported
null/bytes cases. \`tests/test_literal.nim\` covers the NIF literal and file
plugin.

## Vendored toml-test suite

`tests/vendor/toml-test/` is the complete official TOML 1.0.0 fixture set
(717 fixtures, ~2.8 MB) from
[toml-test](https://github.com/toml-lang/toml-test), pinned from its `main`
branch under the MIT license. It is generated from the upstream
`tests/files-toml-1.0.0` list by `tools/vendor_toml_test.sh`.

`MANIFEST` lists each fixture as `valid <path>` or `invalid <path>`.
`tests/test_conformance.nim` checks that:

- valid files parse;
- valid files match their tagged JSON expected output
  (`{"type": "integer", "value": "42"}`), including strings, numbers,
  booleans and all four temporal types;
- invalid files are rejected.

The suite is a hard gate in `ci/check.sh`. To refresh it after upstream
changes:

```sh
cd tome
./tools/vendor_toml_test.sh
./ci/check.sh
```

TOML 1.1 is not a target; the gate is TOML 1.0.0.
