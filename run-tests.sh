#!/usr/bin/env bash
# Runs the cq checks: crush-pkg check (fetches the caison_native git
# dep), capability audit (exactly fs.exists, fs.read), crush-test
# suite, CLI fixture tests.
# Expects a crush 0.13.0 toolchain (or set CRUSH_BIN). Dependency
# sources resolve from CAISON_NATIVE_SRC / CRUSH_TEST_SRC, then
# sibling checkouts, then the crush-pkg cache.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CRUSH_BIN="${CRUSH_BIN:-$HOME/workspace/crush-bin/crush-0.13.0-x86_64-unknown-linux-gnu}"
CRUSH_RUN="${CRUSH_RUN:-$CRUSH_BIN/crush-run}"
CRUSH_PKG="${CRUSH_PKG:-$CRUSH_BIN/crush-pkg}"
OUT="$(mktemp)"
trap 'rm -f "$OUT"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# First existing directory from the arguments, or empty.
first_dir() {
    for d in "$@"; do
        if [ -n "$d" ] && [ -d "$d" ]; then
            echo "$d"
            return
        fi
    done
    echo ""
}

echo "=== 1. crush-pkg check ==="
(cd "$ROOT" && "$CRUSH_PKG" check)

CAISON_NATIVE_SRC="$(first_dir "${CAISON_NATIVE_SRC:-}" "$ROOT/../caison-native-crush/src" "$HOME"/.cache/crush-pkg/git/github.com/caison-native-crush-*/*/src)"
CRUSH_TEST_SRC="$(first_dir "${CRUSH_TEST_SRC:-}" "$ROOT/../crush-test/src" "$HOME/workspace/crush-test/src" "$HOME"/.cache/crush-pkg/git/github.com/crush-test-*/*/src)"
[ -n "$CAISON_NATIVE_SRC" ] || fail "caison_native sources not found (set CAISON_NATIVE_SRC)"
[ -n "$CRUSH_TEST_SRC" ] || fail "crush-test sources not found (set CRUSH_TEST_SRC)"
echo "caison_native: $CAISON_NATIVE_SRC"
echo "crush-test: $CRUSH_TEST_SRC"

run_cq() {
    "$CRUSH_RUN" run -L "$ROOT/src" -L "$CAISON_NATIVE_SRC" \
        --fs --fs-root "$ROOT" --max-steps 50000000 \
        "$ROOT/src/cli.crush" -- "$@" < /dev/null
}

# Stdin form: same run, but stdin is inherited from the caller (a pipe
# or a redirected fixture) instead of /dev/null.
run_cq_stdin() {
    "$CRUSH_RUN" run -L "$ROOT/src" -L "$CAISON_NATIVE_SRC" \
        --fs --fs-root "$ROOT" --max-steps 50000000 \
        "$ROOT/src/cli.crush" -- "$@"
}

# Expect a CLI invocation to print exactly $1 and exit 0.
check_out() {
    local expected="$1"; shift
    local out
    out="$(run_cq "$@")"
    [ "$out" = "$expected" ] || fail "cli $* must print '$expected' (got: $out)"
    echo "OK: cli $*"
}

# Expect a CLI invocation to exit 1 with output containing $1.
expect_error() {
    local want="$1"; shift
    if run_cq "$@" > "$OUT" 2>&1; then
        fail "cli $* must exit 1"
    fi
    grep -qF -- "$want" "$OUT" || fail "cli $* must say '$want' (got: $(cat "$OUT"))"
    echo "OK: cli $* exits 1 ($want)"
}

echo ""
echo "=== 2. Capability audit on src/cli.crush ==="
CAPS_OUT="$("$CRUSH_RUN" caps -L "$ROOT/src" -L "$CAISON_NATIVE_SRC" "$ROOT/src/cli.crush")"
echo "$CAPS_OUT"
echo "$CAPS_OUT" | grep -qE -- "^    --fs(-read-only)?: fs\.exists, fs\.read$" \
    || fail "caps must list exactly fs.exists, fs.read"
if echo "$CAPS_OUT" | grep -qF -- "--polyglot"; then
    fail "caps must not list polyglot"
fi
echo "OK: cq needs only fs.exists, fs.read"

echo ""
echo "=== 3. Running tests/test_cq.crush (powered by crush-test) ==="
"$CRUSH_RUN" run -L "$ROOT/src" -L "$CAISON_NATIVE_SRC" -L "$CRUSH_TEST_SRC" \
    --fs --fs-root "$ROOT" --max-steps 50000000 \
    "$ROOT/tests/test_cq.crush" < /dev/null

echo ""
echo "=== 4. CLI fixture tests ==="
# Default output is JSON: strings come back quoted, CAISON numbers are
# doubles (3 prints as 3.0). --raw prints strings bare.
check_out '"demo"' tests/fixtures/sample.caison name
check_out 'demo' tests/fixtures/sample.caison name --raw
check_out '3.0' tests/fixtures/sample.caison count
check_out '{"x":1.0}' tests/fixtures/sample.caison nested
check_out '["a","b"]' tests/fixtures/sample.caison tags
check_out 'héllo — wörld' tests/fixtures/sample.caison greeting --raw
check_out '{"name":"demo","count":3.0,"ratio":1.5,"flag":true,"nothing":null,"tags":["a","b"],"nested":{"x":1.0},"greeting":"héllo — wörld"}' tests/fixtures/sample.caison

check_out '"alpha"' tests/fixtures/items.caison .items[0].name
check_out 'beta' tests/fixtures/items.caison items[1].name --raw
check_out '3.0' tests/fixtures/items.caison matrix[1][0]
check_out '"0.1.0"' tests/fixtures/items.caison versions.0.version
check_out 'v0.2.0' tests/fixtures/items.caison versions.1.tag --raw
check_out $'"a"\n"b"' tests/fixtures/sample.caison tags --lines
check_out $'a\nb' tests/fixtures/sample.caison tags --lines --raw
check_out '' tests/fixtures/items.caison empty --lines
check_out '"demo"' tests/fixtures/sample.caison name --lines

# Metadata nodes print as wrappers; $segments address them; --unwrap
# strips them recursively.
check_out '{"$value":21.5,"$confidence":0.8}' tests/fixtures/meta.caison temperature
check_out '21.5' tests/fixtures/meta.caison temperature --unwrap
check_out '0.8' tests/fixtures/meta.caison 'temperature.$confidence'
check_out '21.5' tests/fixtures/meta.caison 'temperature.$value'
check_out '{"$value":8080.0,"$annotations":[{"name":"wip","args":null,"properties":{"owner":"foreman"}}]}' tests/fixtures/meta.caison port
check_out '8080.0' tests/fixtures/meta.caison port --unwrap
check_out 'wip' tests/fixtures/meta.caison 'port.$annotations[0].name' --raw
check_out '{"$synthesize":"a complimentary color"}' tests/fixtures/meta.caison accent
check_out '{"$synthesize":"a complimentary color"}' tests/fixtures/meta.caison accent --unwrap
check_out 'route to support' tests/fixtures/meta.caison 'billing or refund issues' --raw
check_out '[1.0,"x",2.0]' tests/fixtures/meta.caison readings --unwrap
check_out $'{"$value":1.0,"$confidence":0.5}\n{"$value":"x","$annotations":[{"name":"note","args":null,"properties":{}}]}\n2.0' tests/fixtures/meta.caison readings --lines
check_out $'1.0\nx\n2.0' tests/fixtures/meta.caison readings --lines --unwrap --raw

check_out 'localhost' tests/fixtures/sections.caison server.host --raw
check_out '3.0' tests/fixtures/sections.caison server.retries
check_out '{"name":"svc","server":{"host":"localhost","retries":3.0},"task.tickets":{"ci":true,"entry":"tasks/tickets.crush"}}' tests/fixtures/sections.caison

expect_error "cq: error: missing key: capsule.nope" tests/fixtures/sample.caison capsule.nope
expect_error "cq: error: missing key: task.tickets" tests/fixtures/sections.caison task.tickets
expect_error "cq: error: index out of bounds: 9" tests/fixtures/items.caison 'items[9].name'
expect_error "cq: error: expected an index in brackets" tests/fixtures/items.caison 'items[]'
expect_error "cq: error: cannot navigate into string at first" tests/fixtures/sample.caison name.first
expect_error "cq: error: no such file" tests/fixtures/nope.caison name
expect_error "cq: error: line " tests/fixtures/bad.caison name
expect_error "cq: error: too many arguments" tests/fixtures/sample.caison name extra
expect_error "cq: error: unknown option: --bogus" tests/fixtures/sample.caison name --bogus

OUT_HELP="$(run_cq --help)"
echo "$OUT_HELP" | grep -qF "usage: cq" || fail "--help must print usage"
echo "OK: --help exits 0"

echo ""
echo "=== 4b. Stdin fixture tests ==="
OUT="$(run_cq_stdin - name < "$ROOT/tests/fixtures/sample.caison")"
[ "$OUT" = '"demo"' ] || fail "stdin scalar query must print \"demo\" (got: $OUT)"
echo "OK: stdin scalar query"

OUT="$(run_cq_stdin - .items[0].name --raw < "$ROOT/tests/fixtures/items.caison")"
[ "$OUT" = "alpha" ] || fail "stdin bracket query --raw must print alpha (got: $OUT)"
echo "OK: stdin bracket query --raw"

OUT="$(run_cq_stdin - temperature --unwrap < "$ROOT/tests/fixtures/meta.caison")"
[ "$OUT" = "21.5" ] || fail "stdin --unwrap query must print 21.5 (got: $OUT)"
echo "OK: stdin --unwrap query"

OUT="$(run_cq_stdin < "$ROOT/tests/fixtures/sample.caison")"
[ "$OUT" = '{"name":"demo","count":3.0,"ratio":1.5,"flag":true,"nothing":null,"tags":["a","b"],"nested":{"x":1.0},"greeting":"héllo — wörld"}' ] || fail "stdin no-arg query must print the whole document (got: $OUT)"
echo "OK: stdin whole-document query"

if run_cq_stdin - name < /dev/null > "$OUT" 2>&1; then
    fail "empty stdin must exit 1"
fi
grep -qF "cq: error: empty input" "$OUT" || fail "empty stdin must say so"
echo "OK: empty stdin exits 1"

if run_cq_stdin - name < "$ROOT/tests/fixtures/bad.caison" > "$OUT" 2>&1; then
    fail "invalid CAISON on stdin must exit 1"
fi
grep -qF "cq: error: line " "$OUT" || fail "invalid CAISON on stdin must show the parser error"
echo "OK: invalid CAISON on stdin exits 1"

echo ""
echo "ALL CQ CHECKS PASSED."
