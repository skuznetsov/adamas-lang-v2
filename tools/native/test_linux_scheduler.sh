#!/usr/bin/env bash
# Compile real Adamas ELF exports and link Linux clients. Compilation may run
# on macOS with a Linux cross C compiler. Run the resulting bin/ files on Linux.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
FIXTURES="$ROOT/spec/native/fixtures/hosted_scheduler"
LINUX="$FIXTURES/linux"
CASES=(heap_probe direct admission cancel deadlines events writing pressure typed_race canary kernel_probe
       messages variants words unions handles pool standalone bounds choice deadlock duplex
       expiry pipeline race timeouts waiters scoped cascade scoped_io interleaved typed_join typed_pipe
       first_success first_pipe timeline settled continuations completions awaiting listening multiplex regions elision parallel_await typed_elision read_into quantum profile reactor reactor_file)
CLI= MANIFEST= TARGET= MODE=debug OUT= CC_COMMAND=cc RUNNER= NM= ACTION=both ONLY= CHECK_OBJECT=

usage() {
    cat <<'USAGE'
Usage: test_linux_scheduler.sh --out DIR [--cli PATH --manifest FILE --target TRIPLE]
       [--mode debug|release] [--cc 'zig cc -target x86_64-linux-musl -static']
       [--nm PATH] [--runner 'qemu-x86_64'] [--case NAME] [--compile-only|--run-only]
       test_linux_scheduler.sh --check-object FILE --target TRIPLE [--nm PATH]

Compile requires a fresh output directory. --run-only needs only --out and
optionally --runner or --case. The executables are written to OUT/bin/NAME. --cc and
--runner are split on whitespace without shell evaluation. For native Linux,
use --cc cc. Cases are heap_probe, direct, admission, cancel, deadlines,
events, writing, pressure, typed_race, canary, kernel_probe, messages, variants,
words, unions, handles, pool, standalone, bounds, choice, deadlock, duplex,
expiry, pipeline, race, timeouts, waiters, scoped, cascade, scoped_io, interleaved,
typed_join, typed_pipe, first_success, first_pipe, timeline, settled, continuations, completions, awaiting, listening, multiplex, regions, elision, parallel_await, typed_elision, read_into, quantum, profile, reactor, and reactor_file.
USAGE
}
die() { printf 'test_linux_scheduler: %s\n' "$*" >&2; exit 1; }
while (($#)); do
    case "$1" in
        --cli|--manifest|--target|--mode|--out|--cc|--runner|--nm|--case|--check-object)
            (($# >= 2)) || die "missing value for $1"
            case "$1" in
                --cli) CLI=$2 ;; --manifest) MANIFEST=$2 ;; --target) TARGET=$2 ;;
                --mode) MODE=$2 ;; --out) OUT=$2 ;; --cc) CC_COMMAND=$2 ;;
                --runner) RUNNER=$2 ;; --nm) NM=$2 ;; --case) ONLY=$2 ;;
                --check-object) CHECK_OBJECT=$2 ;;
            esac
            shift 2 ;;
        --compile-only) [[ $ACTION == both ]] || die "multiple actions"; ACTION=compile; shift ;;
        --run-only) [[ $ACTION == both ]] || die "multiple actions"; ACTION=run; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument $1" ;;
    esac
done
case "$MODE" in debug|release) ;; *) die "invalid mode: $MODE" ;; esac
if [[ -n $TARGET ]]; then
    case "$TARGET" in
        x86_64-unknown-linux-gnu|aarch64-unknown-linux-gnu) ;;
        *) die "unsupported target: $TARGET" ;;
    esac
fi
if [[ -n $ONLY ]]; then
    valid=false
    for name in "${CASES[@]}"; do [[ $ONLY != "$name" ]] || valid=true; done
    [[ $valid == true ]] || die "unknown case: $ONLY"
    CASES=("$ONLY")
fi

find_nm() {
    if [[ -z $NM ]]; then
        if command -v llvm-nm >/dev/null 2>&1; then NM=llvm-nm; else NM=nm; fi
    fi
    command -v "$NM" >/dev/null 2>&1 || die "nm not found: $NM"
}
check_object() {
    local obj=$1 machine imports symbol symbols guard=false
    [[ -f $obj ]] || die "missing object: $obj"
    [[ $(od -An -tx1 -N6 "$obj" | tr -d ' \n') == 7f454c460201 ]] ||
        die "expected little-endian ELF64: $obj"
    machine=$(od -An -tx1 -j18 -N2 "$obj" | tr -d ' \n')
    case "$TARGET:$machine" in
        x86_64-unknown-linux-gnu:3e00|aarch64-unknown-linux-gnu:b700) ;;
        *) die "wrong ELF machine for $TARGET: $obj ($machine)" ;;
    esac
    imports=$("$NM" -u "$obj") || die "cannot inspect imports: $obj"
    while IFS= read -r symbol; do
        [[ -n $symbol ]] || continue
        [[ $TARGET == aarch64-unknown-linux-gnu && $symbol == __stack_chk_guard ]] ||
            die "unexpected import $symbol in $obj"
        guard=true
    done < <(printf '%s\n' "$imports" | awk 'NF {print $NF}')
    [[ $TARGET != aarch64-unknown-linux-gnu || $guard == true ]] || die "missing stack guard: $obj"
    symbols=$("$NM" -a "$obj") || die "cannot inspect symbols: $obj"
    printf '%s\n' "$symbols" | awk '$NF == "__stack_chk_fail" && $(NF-1) == "t" { found=1 } END { exit !found }' ||
        die "missing local stack failure handler: $obj"
}
if [[ -n $CHECK_OBJECT ]]; then
    [[ -n $TARGET ]] || die "--check-object requires --target"
    find_nm
    check_object "$CHECK_OBJECT"
    printf 'Object passed: %s\n' "$CHECK_OBJECT"
    exit 0
fi
[[ -n $OUT ]] || die "--out is required"
if [[ $ACTION != run ]]; then
    [[ -n $CLI && -n $MANIFEST && -n $TARGET ]] || die "compilation needs --cli, --manifest and --target"
    [[ -x $CLI && -f $MANIFEST ]] || die "CLI or manifest unavailable"
    mkdir -p "$OUT"
    OUT=$(cd "$OUT" && pwd)
    [[ -z $(ls -A "$OUT") ]] || die "output directory must be empty: $OUT"
    mkdir "$OUT/src" "$OUT/products" "$OUT/bin" "$OUT/logs"
    find_nm
    read -r -a cc_args <<< "$CC_COMMAND"
    (("${#cc_args[@]}" > 0)) || die "empty C compiler"
    : > "$OUT/witnesses.txt"
    for name in "${CASES[@]}"; do
        printf 'Compiling %s (%s, %s)\n' "$name" "$TARGET" "$MODE"
        if [[ $name == kernel_probe ]]; then
            "${cc_args[@]}" -std=gnu11 -Wall -Wextra -Werror -fstack-protector-strong -fno-builtin \
                -I "$ROOT/src/adamas_v2/native/scheduler" "$LINUX/kernel_probe.c" "$LINUX/guard.c" \
                -o "$OUT/bin/$name"
            printf '%s\n' "$name" >> "$OUT/witnesses.txt"
            continue
        fi
        if [[ $name == canary || $name == standalone || $name == reactor_file ]]; then
            cp "$LINUX/$name.adm" "$OUT/src/$name.adm"
        else
            # Match the existing no-allocation scheduler spec, which annotates
            # the exported function while leaving its helpers unchanged.
            awk 'BEGIN {done=0}
                 !done && /^fun .* : Int32( no alloc)?$/ {
                     if ($0 !~ / no alloc$/) $0 = $0 " no alloc"
                     done=1
                 }
                 {print} END {if (!done) exit 1}' "$FIXTURES/$name.adm" > "$OUT/src/$name.adm"
        fi
        profile_args=()
        if [[ $name == profile || $name == quantum || $name == reactor || $name == reactor_file ]]; then profile_args+=(--scheduler-profile); fi
        if ! "$CLI" --experimental-adamas ${profile_args[@]+"${profile_args[@]}"} --project-root "$OUT/src" --source "$OUT/src/$name.adm" \
            --output-dir "$OUT/products/$name" --toolchain-manifest "$MANIFEST" \
            --target "$TARGET" --mode "$MODE" > "$OUT/logs/$name.json" 2> "$OUT/logs/$name.stderr"; then
            cat "$OUT/logs/$name.json" "$OUT/logs/$name.stderr" >&2
            die "Adamas compilation failed: $name"
        fi
        if [[ $name == standalone ]]; then
            exe="$OUT/products/$name/program"
            imports=$("$NM" -u "$exe") || die "cannot inspect standalone Linux program"
            [[ -x $exe && -z $imports ]] || die "invalid standalone Linux program"
            cp "$exe" "$OUT/bin/$name"
            printf '%s\n' "$name" >> "$OUT/witnesses.txt"
            continue
        fi
        obj="$OUT/products/$name/scalar_export.o"
        header="$OUT/products/$name/scalar_export.h"
        [[ -f $header ]] || die "missing generated header: $header"
        check_object "$obj"
        client="$FIXTURES/$name.c"
        extra=()
        if [[ $name == timeline || $name == settled || $name == continuations || $name == completions || $name == awaiting || $name == listening || $name == multiplex || $name == regions || $name == elision || $name == parallel_await || $name == typed_elision || $name == read_into ]]; then
            virtual="$OUT/products/$name-replay"
            if ! "$CLI" --experimental-adamas --scheduler-replay --project-root "$OUT/src" \
                --source "$OUT/src/$name.adm" --output-dir "$virtual" --toolchain-manifest "$MANIFEST" \
                --target "$TARGET" --mode "$MODE" > "$OUT/logs/$name-replay.json" 2> "$OUT/logs/$name-replay.stderr"; then
                cat "$OUT/logs/$name-replay.json" "$OUT/logs/$name-replay.stderr" >&2
                die "Adamas replay compilation failed: $name"
            fi
            check_object "$virtual/scalar_export.o"
            cp "$virtual/scalar_export.h" "$OUT/products/$name/replay_export.h"
            extra+=("$virtual/scalar_export.o")
        fi
        case "$name" in
            canary|admission|writing) client="$LINUX/$name.c" ;;
            direct|cancel|deadlines|events) client="$FIXTURES/${name}_noalloc.c" ;;
            typed_race) client="$FIXTURES/race.c"; extra+=(-pthread) ;;
            duplex|race|first_pipe) extra+=(-pthread) ;;
            heap_probe|timeline|settled|continuations|completions|awaiting|listening|multiplex|regions|elision|parallel_await|typed_elision|read_into|quantum|profile|reactor|reactor_file)
                if [[ $name == heap_probe || $name == reactor_file ]]; then client="$LINUX/$name.c"; fi
                extra+=("$LINUX/heap_observe.c")
                for symbol in malloc calloc realloc free aligned_alloc posix_memalign read write close poll ppoll fcntl clock_gettime; do
                    extra+=("-Wl,--wrap=$symbol")
                done ;;
        esac
        case "$name" in
            deadlines|events|pressure) extra+=(-include "$LINUX/clock_compat.h") ;;
        esac
        "${cc_args[@]}" -std=gnu11 -Wall -Wextra -Werror -fstack-protector-strong -fno-builtin \
            -I "$OUT/products/$name" "$client" "$LINUX/guard.c" "$obj" ${extra[@]+"${extra[@]}"} \
            -o "$OUT/bin/$name"
        printf '%s\n' "$name" >> "$OUT/witnesses.txt"
    done
fi
if [[ $ACTION != compile ]]; then
    [[ -f $OUT/witnesses.txt ]] || die "missing witness list in $OUT"
    [[ -s $OUT/witnesses.txt ]] || die "empty witness list in $OUT"
    runner_args=()
    if [[ -n $RUNNER ]]; then read -r -a runner_args <<< "$RUNNER"; fi
    ran=false
    while IFS= read -r name; do
        [[ -z $ONLY || $name == "$ONLY" ]] || continue
        [[ $name =~ ^[a-z_]+$ && -x $OUT/bin/$name ]] || die "invalid or missing witness: $name"
        printf 'Running %s\n' "$name"
        ${runner_args[@]+"${runner_args[@]}"} "$OUT/bin/$name"
        ran=true
    done < "$OUT/witnesses.txt"
    [[ $ran == true ]] || die "no matching witness in $OUT"
    printf 'Linux scheduler witnesses passed\n'
else
    printf 'Linux scheduler witnesses compiled in %s/bin\n' "$OUT"
fi
