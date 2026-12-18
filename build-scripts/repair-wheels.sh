#!/bin/bash
set -euo pipefail

# Bundle shared libraries into standalone relocatable casatools/casatasks wheels.
# Used by both .github/workflows/publish-wheels.yml and local Pixi builds.

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"

CONDA_PREFIX_DIR="${CONDA_PREFIX:-}"
WHEELHOUSE_DIR="$PROJECT_ROOT/wheelhouse"
CASATOOLS_DIST="$PROJECT_ROOT/src/casa6/casatools/dist"
CASATASKS_DIST="$PROJECT_ROOT/src/casa6/casatasks/dist"
TMP_BASE="${TMPDIR:-/tmp}"
UID_SUFFIX="$(id -u)"
TOOLS_ENV="$TMP_BASE/casa6-repair-tools-$UID_SUFFIX"
PYTHON_BIN="python3"
REPAIR_TOOL=""
ISOLATED_TOOLS_ENV=false
CLEAN_BUILD=false
CLEAN_WHEELHOUSE=true
CREATE_RHEL8_ALIAS=true
RHEL8_ALIAS_ONLY=false
RUN_VERIFY=false
VERIFY_PYTHON=""
VERIFY_FIND_LINKS=""
VERIFY_NO_INDEX=false

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Repair casatools/casatasks wheels into standalone relocatable wheels in wheelhouse/.

Options:
  --conda-prefix PATH    Conda/Pixi prefix containing shared libraries (default: \$CONDA_PREFIX)
  --wheelhouse DIR       Output directory for repaired wheels (default: <repo>/wheelhouse)
  --tool TOOL            Repair tool: auditwheel (Linux) or delocate (macOS) (default: auto-detect)
  --python PATH          Python executable used to create the repair-tools venv (default: python3)
  --tools-env DIR        Virtualenv path for repair tools (default: \$TMPDIR/casa6-repair-tools-<uid>)
  --isolated-tools-env   Always create/use --tools-env and pip install repair tools from PyPI
  --clean-build          Remove intermediate src/casa6/*/build dirs before repair (CI disk saver)
  --no-clean-wheelhouse  Keep existing .whl files in wheelhouse before writing new ones
  --no-rhel8-alias       Skip creating the manylinux_2_28_x86_64 compatibility alias on Linux
  --rhel8-alias-only     Only create the manylinux_2_28_x86_64 alias in wheelhouse and exit
  --verify               Run verify-wheels.sh after repair (before creating RHEL 8 alias)
  --verify-python PATH   Python executable passed to verify-wheels.sh --python
  --find-links DIR       Passed to verify-wheels.sh --find-links (requires --verify)
  --no-index             Passed to verify-wheels.sh --no-index (requires --verify)
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --conda-prefix)
            CONDA_PREFIX_DIR="${2:?Missing value for --conda-prefix}"
            shift 2
            ;;
        --wheelhouse)
            WHEELHOUSE_DIR="${2:?Missing value for --wheelhouse}"
            shift 2
            ;;
        --tool)
            REPAIR_TOOL="${2:?Missing value for --tool}"
            shift 2
            ;;
        --python)
            PYTHON_BIN="${2:?Missing value for --python}"
            shift 2
            ;;
        --tools-env)
            TOOLS_ENV="${2:?Missing value for --tools-env}"
            shift 2
            ;;
        --isolated-tools-env)
            ISOLATED_TOOLS_ENV=true
            shift
            ;;
        --clean-build)
            CLEAN_BUILD=true
            shift
            ;;
        --no-clean-wheelhouse)
            CLEAN_WHEELHOUSE=false
            shift
            ;;
        --no-rhel8-alias)
            CREATE_RHEL8_ALIAS=false
            shift
            ;;
        --rhel8-alias-only)
            RHEL8_ALIAS_ONLY=true
            shift
            ;;
        --verify)
            RUN_VERIFY=true
            shift
            ;;
        --verify-python)
            VERIFY_PYTHON="${2:?Missing value for --verify-python}"
            shift 2
            ;;
        --find-links)
            VERIFY_FIND_LINKS="${2:?Missing value for --find-links}"
            shift 2
            ;;
        --no-index)
            VERIFY_NO_INDEX=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

create_rhel8_alias() {
    echo "=== Creating RHEL 8 / Rocky 8 compatibility wheel alias ==="
    # The binary symbols require glibc <= 2.27 and GLIBCXX <= 3.4.29.
    # On RHEL 8 / Rocky 8 (glibc 2.28), users running within a Conda/Pixi
    # environment or with 'module load gcc/11+' have GLIBCXX_3.4.29 available.
    # Generating a manylinux_2_28_x86_64 alias allows standard pip to install it.
    shopt -s nullglob
    local whls=("$WHEELHOUSE_DIR"/casatools*manylinux*.whl)
    shopt -u nullglob

    if [[ ${#whls[@]} -eq 0 ]]; then
        echo "No manylinux casatools wheel found in $WHEELHOUSE_DIR; skipping alias."
        return 0
    fi

    for whl in "${whls[@]}"; do
        if [[ -f "$whl" ]]; then
            local alias_whl
            alias_whl=$(echo "$whl" | sed -E 's/manylinux_[0-9]+_[0-9]+_x86_64/manylinux_2_28_x86_64/')
            if [[ "$whl" != "$alias_whl" ]]; then
                echo "Creating compatibility alias: $alias_whl from $(basename "$whl")"
                cp -p "$whl" "$alias_whl"
            fi
        fi
    done

    echo "All wheels in $WHEELHOUSE_DIR:"
    ls -lh "$WHEELHOUSE_DIR"/
}

if [[ "$RHEL8_ALIAS_ONLY" == true ]]; then
    create_rhel8_alias
    exit 0
fi

# Auto-detect repair tool from host OS if not specified
if [[ -z "$REPAIR_TOOL" ]]; then
    case "$(uname -s)" in
        Linux)  REPAIR_TOOL="auditwheel" ;;
        Darwin) REPAIR_TOOL="delocate" ;;
        *)
            echo "Error: Unsupported OS '$(uname -s)'. Specify --tool auditwheel|delocate." >&2
            exit 1
            ;;
    esac
fi

if [[ "$REPAIR_TOOL" != "auditwheel" && "$REPAIR_TOOL" != "delocate" ]]; then
    echo "Error: Invalid --tool '$REPAIR_TOOL'. Expected 'auditwheel' or 'delocate'." >&2
    exit 1
fi

if [[ -z "$CONDA_PREFIX_DIR" ]]; then
    echo "Error: Conda/Pixi prefix not set. Run via 'pixi run' or pass --conda-prefix <path>." >&2
    exit 1
fi

if [[ ! -d "$CONDA_PREFIX_DIR/lib" ]]; then
    echo "Error: Expected library directory not found: $CONDA_PREFIX_DIR/lib" >&2
    exit 1
fi

shopt -s nullglob
CASATOOLS_WHEELS=("$CASATOOLS_DIST"/*.whl)
CASATASKS_WHEELS=("$CASATASKS_DIST"/*.whl)
shopt -u nullglob

if [[ ${#CASATOOLS_WHEELS[@]} -eq 0 ]]; then
    echo "Error: No casatools wheel found in $CASATOOLS_DIST. Run build-casatools first." >&2
    exit 1
fi

if [[ ${#CASATASKS_WHEELS[@]} -eq 0 ]]; then
    echo "Error: No casatasks wheel found in $CASATASKS_DIST. Run build-casatasks first." >&2
    exit 1
fi

echo "Discovered Conda Prefix: $CONDA_PREFIX_DIR"
mkdir -p "$WHEELHOUSE_DIR"
if [[ "$CLEAN_WHEELHOUSE" == true ]]; then
    rm -f "$WHEELHOUSE_DIR"/*.whl
fi

REPAIR_PATH="$PATH"

setup_tools_env() {
    local target_py_ver existing_py_ver=""
    target_py_ver=$("$PYTHON_BIN" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
    if [[ -x "$TOOLS_ENV/bin/python" ]]; then
        existing_py_ver=$("$TOOLS_ENV/bin/python" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)
    fi
    if [[ "$existing_py_ver" != "$target_py_ver" ]]; then
        rm -rf "$TOOLS_ENV"
        "$PYTHON_BIN" -m venv "$TOOLS_ENV"
    fi

    "$TOOLS_ENV/bin/pip" install --upgrade pip
    REPAIR_PATH="$TOOLS_ENV/bin:$PATH"
}

have_preinstalled_tools() {
    if [[ "$ISOLATED_TOOLS_ENV" == true ]]; then
        return 1
    fi

    local candidate_path="$PATH"
    if [[ -d "$CONDA_PREFIX_DIR/bin" ]]; then
        candidate_path="$CONDA_PREFIX_DIR/bin:$PATH"
    fi

    if [[ "$REPAIR_TOOL" == "auditwheel" ]]; then
        if PATH="$candidate_path" command -v auditwheel >/dev/null 2>&1 \
            && PATH="$candidate_path" command -v patchelf >/dev/null 2>&1; then
            REPAIR_PATH="$candidate_path"
            return 0
        fi
    elif [[ "$REPAIR_TOOL" == "delocate" ]]; then
        if PATH="$candidate_path" command -v delocate-wheel >/dev/null 2>&1; then
            REPAIR_PATH="$candidate_path"
            return 0
        fi
    fi

    return 1
}

USE_PREINSTALLED_TOOLS=false
if have_preinstalled_tools; then
    USE_PREINSTALLED_TOOLS=true
    echo "=== Using pre-installed repair tools ==="
else
    setup_tools_env
fi

if [[ "$CLEAN_BUILD" == true ]]; then
    echo "=== Cleaning intermediate build directories ==="
    rm -rf \
        "$PROJECT_ROOT/src/casa6/casatasks/build" \
        "$PROJECT_ROOT/src/casa6/casatools/casacore/build" \
        "$PROJECT_ROOT/src/casa6/casatools/build" \
        "$PROJECT_ROOT/src/casa6/build"
fi

if [[ "$REPAIR_TOOL" == "auditwheel" ]]; then
    if [[ "$USE_PREINSTALLED_TOOLS" == false ]]; then
        echo "=== Installing auditwheel and patchelf ==="
        "$TOOLS_ENV/bin/pip" install auditwheel patchelf
    fi

    echo "=== Repairing casatools wheel via auditwheel ==="
    for whl in "${CASATOOLS_WHEELS[@]}"; do
        PATH="$REPAIR_PATH" LD_LIBRARY_PATH="$CONDA_PREFIX_DIR/lib:${LD_LIBRARY_PATH:-}" \
            auditwheel repair "$whl" \
                --exclude libcuda.so.1 \
                -w "$WHEELHOUSE_DIR/"
    done

elif [[ "$REPAIR_TOOL" == "delocate" ]]; then
    if [[ "$USE_PREINSTALLED_TOOLS" == false ]]; then
        echo "=== Installing delocate ==="
        "$TOOLS_ENV/bin/pip" install delocate
    fi

    echo "=== Repairing casatools wheel via delocate ==="
    for whl in "${CASATOOLS_WHEELS[@]}"; do
        PATH="$REPAIR_PATH" DYLD_LIBRARY_PATH="$CONDA_PREFIX_DIR/lib:${DYLD_LIBRARY_PATH:-}" \
            delocate-wheel --sanitize-rpaths -v -w "$WHEELHOUSE_DIR/" "$whl"
    done
fi

echo "=== Packaging casatasks wheel ==="
cp "${CASATASKS_WHEELS[@]}" "$WHEELHOUSE_DIR/"

echo "Standalone wheels ready for distribution:"
ls -lh "$WHEELHOUSE_DIR/"

if [[ "$RUN_VERIFY" == true ]]; then
    verify_args=(--wheelhouse "$WHEELHOUSE_DIR")
    if [[ -n "$VERIFY_PYTHON" ]]; then
        verify_args+=(--python "$VERIFY_PYTHON")
    fi
    if [[ -n "$VERIFY_FIND_LINKS" ]]; then
        verify_args+=(--find-links "$VERIFY_FIND_LINKS")
    fi
    if [[ "$VERIFY_NO_INDEX" == true ]]; then
        verify_args+=(--no-index)
    fi
    bash "$PROJECT_ROOT/build-scripts/verify-wheels.sh" "${verify_args[@]}"
fi

if [[ "$REPAIR_TOOL" == "auditwheel" && "$CREATE_RHEL8_ALIAS" == true ]]; then
    create_rhel8_alias
fi
