# tome design

## Pipeline

\`tome/parse.nim\` is a hand-written recursive-descent reader for TOML 1.0.0:

1. **Validation.** \`parseToml\` checks the byte limit, validates the whole
   input as UTF-8 and tolerates a leading BOM.
2. **Scanner/parser.** One cursor tracks byte offset, line and column. Strings,
   numbers, temporal literals, arrays and inline tables are parsed directly;
   comments and blank lines are skipped by the block grammar.
3. **Table semantics.** Headers can reopen and extend tables, so the parser
   builds a small mutable tree (\`TomlNode\`) with per-table flags
   (\`inline\`, \`explicit\`, \`implicit\`, \`dotted\`). This is where duplicate
   keys, redefined tables, closed inline tables, static-array extension and
   value/table conflicts are rejected.
4. **Emission.** Once the document is accepted, the mutable tree is walked once
   into a \`lattice.ValueBuilder\`. The NIF buffer is append-only; no table is
   reopened after emission.

The mutable intermediate is deliberate: a flat NIF buffer is excellent for
reading and sharing, but TOML's header semantics require revisiting earlier
parts of the document. Reopening a NIF tree would be more fragile than a
throw-away tree that is validated before a single token is emitted.

## Values

| TOML | \`lattice\` |
|---|---|
| string | \`vkString\` |
| integer | \`vkInt\` |
| float | \`vkFloat\` |
| boolean | \`vkBool\` |
| offset/local date-time, local date, local time | \`vkDateTime\` + \`DateTimeKind\` |
| array | \`vkArray\` |
| table | \`vkObject\` (ordered) |

Temporal literals are stored in canonical RFC 3339 form. The parser accepts all
four TOML 1.0.0 shapes, the `T`/`t`/space delimiter, fractional seconds up to
nanoseconds (longer fractions are truncated, never rounded) and `Z`/numeric
offsets. A date followed by a space is only read as a date-time when a time
actually follows; otherwise the space is a delimiter.

## Writer

\`tome/write.nim\` is deterministic and data-first:

- scalar keys and plain arrays are written before sub-tables;
- an object value becomes a \`[table]\` header;
- an array whose elements are all objects becomes \`[[table]]\`;
- keys are bare when they match \`[A-Za-z0-9_-]+\`, otherwise basic strings;
- strings use basic-string escapes; floats always carry a dot or exponent;
- temporal values are written unquoted;
- nulls and bytes are rejected as \`teCodec\`.

Round-trip equality is structural (\`lattice.ValueNode ==\`), not textual:
comments, inline-table spelling and header order are not preserved.

## Plugin

\`src/tome/deps/tomeplugin.nim\` imports \`tome/parse\` itself, so the compile
time and runtime grammars cannot drift. \`toml"..."\` and \`tomlFile("...")\` are
parsed during the build, then expanded to \`ValueBuilder\` calls. The generated
program does not parse the text again. \`tomlFile\` resolves relative to the
source file containing the template and calls \`dependsOn\`, so editing the file
invalidates the plugin cache. The plugin limit is 256 KiB and 128 levels.