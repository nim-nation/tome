## Compile-time TOML literals and embedded files.
##
## Use these for defaults and fixtures fixed in the source. The plugin parses
## and validates at compile time, then expands to `ValueBuilder` calls, so the
## runtime does not parse the text again. Untrusted or user-editable files
## belong to `parseTomlFile` at runtime.

import lattice

export lattice

template toml*(s: static string): ValueNode {.plugin: "deps/tomeplugin".}

template tomlFile*(path: static string): ValueNode {.plugin: "deps/tomeplugin".}