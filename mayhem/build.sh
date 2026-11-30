#!/usr/bin/env bash
#
# mayhem/build.sh — build MoarVM twice in the source tree:
#   1. an ORACLE build with upstream's normal flags  -> mayhem/out/test/{bin/moar,lib/libmoar.so}
#      (used only by mayhem/test.sh)
#   2. a FUZZ build: libmoar + moar compiled with afl-clang-fast (AFL coverage), ASan+UBSan (halting)
#      and DWARF 3 -> mayhem/out/fuzz/{bin/moar,lib/libmoar.so}, plus the file-input harnesses in
#      mayhem/harnesses/ linked against it -> mayhem/out/fuzz/bin/{string_decode,decodestream}.
#
# MoarVM's git submodules (3rdparty/*) are served from the in-image cache under
# /opt/toolchains/deps/<name>-<sha>/src that mayhem/Dockerfile fetched at the gitlink commits, so a
# re-run needs no network. Re-runnable: each step reconfigures and reinstalls over the old tree.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${AFL_CC:=afl-clang-fast}"
export AFL_QUIET=1

cd "$SRC"
OUT="$SRC/mayhem/out"
mkdir -p "$OUT"

# 0) Submodules from the in-image cache. A submodule that is already checked out at its gitlink
#    commit (e.g. a CI checkout with submodules) is left alone; git submodule update is a no-op then.
if [ -d .git ] || [ -f .git ]; then
  git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | while read -r key path; do
    sha=$(git ls-tree HEAD "$path" | awk '{print $3}')
    cache="/opt/toolchains/deps/$(basename "$path")-$sha/src"
    if [ -d "$cache" ]; then
      git config "submodule.$path.url" "$cache"
    fi
  done
  # The cache is root-owned and served over the file transport: allow both for this one command
  # through a throwaway global config (git honours safe.directory only from protected config).
  gitcfg=$(mktemp)
  printf '[safe]\n\tdirectory = *\n[protocol "file"]\n\tallow = always\n' > "$gitcfg"
  GIT_CONFIG_GLOBAL="$gitcfg" git submodule update --init
  rm -f "$gitcfg"
  # Configure.pl's own `git submodule sync` would point the URLs back at GitHub; with every
  # submodule already at its commit its `submodule update` is then a no-op, so no network is needed.
fi

# Remove the previous build's objects before each of the two builds. `make realclean` needs the
# generated Makefile, which `git clean -ffdX` deletes; the objects inside the submodules (3rdparty/*)
# survive that clean, so wipe them per submodule too (only untracked build output is removed).
clean_tree() {
  make realclean >/dev/null 2>&1 || true
  git submodule foreach --quiet 'git clean -qffdx' >/dev/null 2>&1 || true
}

# 1) Oracle build: upstream's normal flags (+ optional COVERAGE_FLAGS).
clean_tree
env -u CFLAGS -u LDFLAGS CFLAGS="$COVERAGE_FLAGS" LDFLAGS="$COVERAGE_FLAGS" \
  perl Configure.pl --prefix="$OUT/test" --cc "$CC" --compiler clang
make -j"$MAYHEM_JOBS" install

# 2) Fuzz build. mimalloc is off so ASan sees every heap object; the JIT is off because its
#    machine code is invisible to the sanitizers (and its emitter computes offsets from a NULL
#    MVMThreadContext, which UBSan's `null` check halts on).
#    -DHAVE_ALIGNOF=1: src/moar.h picks __alignof__ only when HAVE_ALIGNOF is set, which nothing in
#    upstream's build defines, so ALIGNOF() falls back to measuring a member of a NULL struct pointer.
#    UBSan's `null` check halts on that during MVM_vm_create_instance (P6int.c:17), i.e. on every
#    input. __alignof__ yields the same values on this platform and keeps the `null` check enabled.
#    -fno-sanitize=alignment: MoarVM reads bytecode operands and string buffers with deliberately
#    unaligned loads (bytecodedump.c, memmem32.c, ...), which x86-64 permits; UBSan's alignment
#    check would halt on nearly every input. ASan and every other UBSan check stay on and halting.
FUZZ_RELAX="-DHAVE_ALIGNOF=1 -fno-sanitize=alignment"
clean_tree
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.c -o "$OUT/lsan_off.o"
CFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS $FUZZ_RELAX" \
LDFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -fno-sanitize=alignment $OUT/lsan_off.o" \
  perl Configure.pl --prefix="$OUT/fuzz" --cc "$AFL_CC" --compiler clang --no-mimalloc --no-jit
make -j"$MAYHEM_JOBS" install

# 3) File-input harnesses over the public libmoar API.
P="$OUT/fuzz"
INC=(-I"$P/include/moar")
for d in "$P"/include/*/; do INC+=(-I"$d"); done
for h in string_decode decodestream; do
  "$AFL_CC" $SANITIZER_FLAGS $DEBUG_FLAGS $FUZZ_RELAX -O1 "${INC[@]}" "$SRC/mayhem/harnesses/$h.c" "$OUT/lsan_off.o" \
    -L"$P/lib" -Wl,-rpath,"$P/lib" -lmoar -o "$P/bin/$h"
done
echo "built: $(ls "$P/bin")"
