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

## Vendored toml-test subset

\`tests/vendor/toml-test/\` contains a representative subset of the official
[toml-test](https://github.com/toml-lang/toml-test) fixtures, pinned from its
\`main\` branch under the MIT license. \`MANIFEST\` lists each fixture as
\`valid <path>\` or \`invalid <path>\`, and \`tests/test_conformance.nim\` checks
that valid files parse and invalid files are rejected.

The current subset is a smoke gate, not full conformance: it checks
parse/no-parse, not the expected tagged JSON. To extend it:

1. Read \`tests/files-toml-1.0.0\` in the upstream repository; it is the
   authoritative 1.0.0 file list.
2. Copy the chosen \`.toml\` files under \`tests/vendor/toml-test/\`.
3. Append their relative paths to \`MANIFEST\`.
4. Run \`./ci/check.sh\`.

The next production gate is full 1.0.0 coverage with value comparison. The
upstream expected format is tagged JSON (\`{"type": "integer", "value": "42"}\`);
a runner can parse it with \`lattice/json\` and compare it against the value
tree, then move the whole suite under \`tests/vendor/toml-test\` and delete the
subset.