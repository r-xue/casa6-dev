#!/bin/bash
set -euo pipefail

# Remove a CMake build directory if an existing CMakeCache.txt belongs to a
# different CONDA_PREFIX (or fell back to /usr/local after an interrupted
# reconfigure). Prevents CMake from deleting CMakeCache.txt mid-configure and
# dropping command-line -D flags when switching Pixi environments.

BUILD_DIR="${1:?Usage: clean-stale-cmake-cache.sh <build-dir> <expected-prefix>}"
EXPECTED_PREFIX="${2:?Usage: clean-stale-cmake-cache.sh <build-dir> <expected-prefix>}"

CACHE_FILE="$BUILD_DIR/CMakeCache.txt"
if [[ ! -f "$CACHE_FILE" ]]; then
    exit 0
fi

normalize_dir() {
    local p="${1%/}"
    if [[ -z "$p" ]]; then
        echo ""
        return 0
    fi
    if [[ -d "$p" ]]; then
        (cd -P "$p" 2>/dev/null && pwd) || echo "$p"
    else
        echo "$p"
    fi
}

normalize_file() {
    local f="$1"
    if [[ "$f" != /* ]]; then
        echo "$f"
        return 0
    fi
    echo "$(normalize_dir "$(dirname "$f")")/$(basename "$f")"
}

expected_norm=$(normalize_dir "$EXPECTED_PREFIX")
cached_prefix_raw=$(grep -m1 '^CMAKE_INSTALL_PREFIX:' "$CACHE_FILE" | cut -d= -f2- || true)
cached_prefix=$(normalize_dir "$cached_prefix_raw")
cached_fc_raw=$(grep -m1 '^CMAKE_Fortran_COMPILER:' "$CACHE_FILE" | cut -d= -f2- || true)
cached_fc=$(normalize_file "$cached_fc_raw")

if [[ "$cached_prefix" != "$expected_norm" ]] \
    || { [[ "$cached_fc" == /* ]] && [[ "$cached_fc" != "$expected_norm/"* ]]; }; then
    echo "Detected stale CMake cache in $BUILD_DIR (cached prefix: '${cached_prefix_raw:-<unset>}', expected: '$EXPECTED_PREFIX'); cleaning..."
    rm -rf "$BUILD_DIR"
fi
