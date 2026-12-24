# cq

Print a value from a CAISON document by dotted path, from a file or
stdin. A small Crush CLI composing
[caison_native](https://github.com/nixpt/caison-native-crush)
(which landed in the capsules registry on 2026-12-15) — the CAISON
sibling of tq (TOML) and jpath (JSON): same path syntax, same output
modes.

```sh
cq data.caison .items[0].name               # bracket path
cq data.caison temperature                  # {"$value":21.5,"$confidence":0.8}
cq data.caison temperature --unwrap         # 21.5
echo 'a: 1' | cq - a                        # stdin in: 1.0
cq data.caison tags --lines                 # one element per line
```

Three examples on a document with metadata:

```sh
$ cat card.caison
temperature: 21.5 ~0.8
port: 8080 @wip { owner: "foreman" }
~"billing or refund issues": "route to support"

$ cq card.caison temperature
{"$value":21.5,"$confidence":0.8}
$ cq card.caison temperature --unwrap
21.5
$ echo 'temperature: 21.5 ~0.8' | cq - temperature.$confidence
0.8
```

## Behavior

- Input is a file or stdin: `cq <file> [path]`, `cq - [path]`
  (stdin), or `cq` with no arguments at all (stdin, whole document).
  A single argument is always a file — use `-` to query stdin with a
  path.
- The path is dotted segments, identical to jpath. A leading dot is
  allowed, and segments may carry bracket indexes: `.items[0].name`,
  `items[0]`, bare `[0]` on a top-level array, `a[0][1]`. The
  numeric-segment form (`versions.0.version`) still works — brackets
  are a superset. On a map a segment is a key; on an array a segment
  must be all digits and is an index. Empty path (or `.`) is the
  whole document.
- Parsing is caison_native's SPEC section 6 JSON projection: maps,
  arrays, strings, floats, bools, null. All CAISON numbers are
  doubles, so `count: 3` prints as `3.0`. Keys print in document
  order.
- Metadata nodes print as wrappers and are returned as-is:
  `temperature: 21.5 ~0.8` is `{"$value":21.5,"$confidence":0.8}`,
  an annotation adds `$annotations` (a list of
  `{name, args, properties}`), and `@synthesize("...")` projects to
  `{"$synthesize":"..."}`. The segments `$value`, `$confidence`, and
  `$annotations` address the wrapper directly
  (`temperature.$confidence` above). A semantic key
  (`~"billing or refund issues": ...`) projects to its text as a
  plain key, so the whole text is one path segment, quoted by the
  shell.
- `--unwrap` strips every metadata wrapper recursively before
  printing: each `{$value, ...}` node becomes its `$value`, through
  maps and arrays. A `{$synthesize: ...}` map has no `$value` and is
  left as-is.
- Default output is JSON: strings come back JSON-quoted, objects and
  arrays as compact JSON via `json.stringify`.
- `--raw` prints string values bare, without quotes; objects,
  arrays, numbers, bools, and null are unchanged.
- `--lines` prints arrays one element per line, each element rendered
  as in the current mode (JSON, or bare strings with `--raw`;
  `--unwrap` applies first). An empty array prints nothing. On a
  non-array it prints the single value.
- Missing file, missing key, a bad path, a non-numeric segment on an
  array, an out-of-bounds index, navigating into a scalar, an
  unknown option, or a parse error prints `cq: error: ...` and exits
  1. Parse errors carry the parser's position:
  `cq: error: line 3, col 1: expected a value`. Loud failure, never
  silent, never a partial answer. Empty stdin is an error
  (`cq: error: empty input`); an empty file is a valid empty
  document and prints `{}`.

## Library

`cq_parse`, `cq_query`, and `cq_unwrap` are pub functions:

```crush
import cq { cq_parse, cq_query, cq_unwrap }

let doc = cq_parse(text)          // projection value, or "error: ..."
let temp = cq_query(doc, "temperature.$confidence")
let bare = cq_unwrap(doc)         // metadata stripped, recursively
```

Failures come back as `"error: ..."` strings (the capsule-deps
convention), never throws. One ambiguity is inherent: a document
string value that itself starts with `error:` is indistinguishable
from a query error.

The implementation lives in `src/cli.crush`, the capsule entry,
because the package is named `cq` and `import cq` resolves to the
entry — the entry cannot import `src/cq.crush` without an import
cycle (probed on 0.13.0). `src/cq.crush` re-exports the same pub
helpers for `-L src` consumers and the unit tests. File reading
lives in the CLI entry.

## Capabilities

`cq` needs exactly `--fs: fs.exists, fs.read` (see `crush-run caps`).
`io.print` and `io.read_line` are ambient; caison_native is
zero-cap. No network, no other grants. Note: errors print to stdout
— 0.13.0 has no stderr print — so the non-zero exit is what marks a
failure.

Stdin works on 0.13.0: `io.read_line` reads one line per call and
returns null at EOF (verified live, no grant needed). One caveat:
crush-run enforces capabilities statically, so the program still
needs `--fs` granted at launch even in stdin mode, because file mode
in the same binary references `fs.*`. Importing the library surface
needs the grant for the same reason. A zero-cap stdin-only build
would need a separate binary.

## Limits

- Dotted paths split on `.`; keys containing dots are not
  addressable. That includes dotted section names: `[task.tickets]`
  projects to one literal `"task.tickets"` key (caison_native does
  not nest section names), so `cq errands.caison task.tickets` is a
  missing-key error in v0.1.0 — print the whole document instead.
  A longest-prefix key fallback is a possible v0.2 change.
- Bracket contents must be digits — `items["a.b"]` is not supported.
- A numeric segment on a map is a key, not an index. No negative
  indices.
- Path arguments starting with `-` are treated as options.
- `fs.read` is text-only; a non-UTF-8 file fails at read time.

## Tests

```sh
./run-tests.sh
```

Four stages: `crush-pkg check` (fetches the caison_native git dep),
capability audit (exactly `fs.exists, fs.read`), crush-test suite
(20 tests), CLI fixture tests (exact stdout and exit codes,
including bracket paths, `--raw`/`--lines`/`--unwrap`, metadata
segments, sections, non-ASCII, and stdin). Dependency sources
resolve from `CAISON_NATIVE_SRC` / `CRUSH_TEST_SRC`, then sibling
checkouts, then the crush-pkg cache.

## Status

v0.1.0, local only. Not published yet. When it is: public repo +
tag, then a PR to `nixpt/capsules` adding the registry entry under
the name `cq-cli` (the registry name regex needs 3+ characters, the
same rename pattern as tq -> tq-cli), category `cli`.
