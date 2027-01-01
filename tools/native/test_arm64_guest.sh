#!/usr/bin/env bash
# Keep compiler caches, build products and the signed VM host private to this run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/adamas-guest.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export TMPDIR="$work" TMP="$work" TEMP="$work"
export CRYSTAL_CACHE_DIR="$work/crystal" CLANG_MODULE_CACHE_PATH="$work/clang"
export LLVM_CACHE_DIR="$work/llvm" XDG_CACHE_HOME="$work/xdg"

if [[ -z ${ADAMAS_CRYSTAL:-} ]]; then
    main=$(dirname "$(git -C "$here" rev-parse --path-format=absolute --git-common-dir)")
    revision=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["oracle"]["commit"])' \
        "$here/../oracle/oracle-manifest.json")
    ADAMAS_CRYSTAL="$main/.cache/oracle/crystal-$revision/source/.build/crystal"
fi
if [[ ! -x $ADAMAS_CRYSTAL ]]; then
    echo "Set ADAMAS_CRYSTAL to the pinned Crystal 1.21.1 executable under source/.build" >&2
    exit 1
fi
pin=$(cd "$(dirname "$ADAMAS_CRYSTAL")/.." && pwd)
export CRYSTAL_PATH="$pin/lib:$pin/src"
"$ADAMAS_CRYSTAL" run "$here/arm64_guest/boot.cr" --threads 4 -- "$@"
