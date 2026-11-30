#!/usr/bin/env bash
#
# mayhem/test.sh — known-answer tests for MoarVM, run on the ORACLE build (mayhem/out/test, upstream's
# normal flags) that mayhem/build.sh produced. MoarVM's own test suites live in NQP/Rakudo, so this
# runs the NQP compiler's bootstrap bytecode (mayhem/test-fixtures/nqp-stage0) on `moar` and checks
# the exact output of small programs (bytecode loading, deserialization, interpreter, strings,
# encodings, regexes, bigints), plus `moar --version` and `moar --dump`.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}


MOAR="$SRC/mayhem/out/test/bin/moar"
STAGE0="$SRC/mayhem/test-fixtures/nqp-stage0"
[ -x "$MOAR" ] || { echo "missing $MOAR — run mayhem/build.sh first" >&2; emit_ctrf moarvm-kat 0 1; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/moartest.XXXXXX"); trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

pass=0; fail=0
check() {  # check <name> <expected> <actual>
  if [ "$2" == "$3" ]; then pass=$((pass+1)); echo "ok   $1";
  else fail=$((fail+1)); echo "FAIL $1"; echo "  expected: $(printf %q "$2")"; echo "  actual:   $(printf %q "$3")"; fi
}
nqp() { "$MOAR" --libpath="$STAGE0" "$STAGE0/nqp.moarvm" -e "$1" 2>&1; }

# The version string comes from `git describe --tags` when .git exists (else VERSION), and the
# CI checkout of the fork has no tags, so only assert the fixed banner + JIT suffix, not the number.
check version "This is MoarVM version X built with JIT support" \
  "$("$MOAR" --version 2>&1 | sed -E 's/^This is MoarVM version [^ ]* built/This is MoarVM version X built/')"
dump=$("$MOAR" --dump "$SRC/mayhem/moar/testsuite/ModuleLoader.moarvm" 2>&1)
check dump-header "MoarVM dump of binary compilation unit:" "$(printf '%s\n' "$dump" | sed -n 2p)"
check dump-sc "  SC_0 : CDC5D670664DE1C02F4EC160AACF0280E17D4D0A-0" "$(printf '%s\n' "$dump" | sed -n 4p)"
check dump-callsites "true" "$([ "$(printf '%s\n' "$dump" | grep -c '^  Callsite_')" -gt 10 ] && echo true)"
check nqp-arith "3" "$(nqp 'say(1+2)')"
check nqp-join "b,a,c" "$(nqp 'say(nqp::join(",", nqp::list("b","a","c")))')"
check nqp-uc "STRASSE" "$(nqp 'say(nqp::uc("straße"))')"
check nqp-flip "olléh" "$(nqp 'say(nqp::flip("héllo"))')"
check nqp-num "4" "$(nqp 'say(nqp::sqrt_n(16.0))')"
check nqp-hash "2" "$(nqp 'my %h; %h<a> := 1; %h<b> := 2; say(nqp::elems(%h))')"
check nqp-regex "123" "$(nqp 'say(~("abc123def" ~~ /\d+/))')"
check nqp-radix "255" "$(nqp 'say(nqp::radix(16, "ff", 0, 0)[0])')"
check nqp-sprintf "00042|x" "$(nqp 'say(nqp::sprintf("%05d|%s", [42, "x"]))')"
check nqp-index "6" "$(nqp 'say(nqp::index("hello world", "wor"))')"
check nqp-sub "15" "$(nqp 'sub f($n) { $n < 1 ?? 0 !! $n + f($n - 1) }; say(f(5))')"

emit_ctrf moarvm-kat "$pass" "$fail"
