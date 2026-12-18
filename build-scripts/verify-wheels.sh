#!/bin/bash
set -euo pipefail

# Verify standalone repaired casatools/casatasks wheels in a clean virtual environment.
# Used by both .github/workflows/publish-wheels.yml and local verification runs.

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"

TMP_BASE="${TMPDIR:-/tmp}"
UID_SUFFIX="$(id -u)"
WHEELHOUSE_DIR="$PROJECT_ROOT/wheelhouse"
TEST_ENV="$TMP_BASE/casa6-clean-test-$UID_SUFFIX"
PYTHON_BIN="python3"
MOCK_DATA_DIR="$TMP_BASE/casa6-mock-data-$UID_SUFFIX"
SITECONFIG_FILE="$TMP_BASE/casa6-siteconfig-$UID_SUFFIX.py"
FIND_LINKS_DIR=""
NO_INDEX=false

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Install and import-test repaired casatools/casatasks wheels from wheelhouse/
in a fresh virtual environment without downloading casarundata.

Options:
  --wheelhouse DIR   Directory containing repaired wheels (default: <repo>/wheelhouse)
  --python PATH      Python executable used to create the test venv (default: python3)
  --test-env DIR     Virtualenv path for verification (default: \$TMPDIR/casa6-clean-test-<uid>)
  --find-links DIR   Additional wheel directory/URL passed to pip --find-links
  --no-index         Pass --no-index to pip install (for offline container verification)
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --wheelhouse)
            WHEELHOUSE_DIR="${2:?Missing value for --wheelhouse}"
            shift 2
            ;;
        --python)
            PYTHON_BIN="${2:?Missing value for --python}"
            shift 2
            ;;
        --test-env)
            TEST_ENV="${2:?Missing value for --test-env}"
            shift 2
            ;;
        --find-links)
            FIND_LINKS_DIR="${2:?Missing value for --find-links}"
            shift 2
            ;;
        --no-index)
            NO_INDEX=true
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

# 1. Provide mock measures anchor and disable 800MB casarundata auto-download
mkdir -p "$MOCK_DATA_DIR/geodetic/IERSeop2000"
cat << EOF > "$SITECONFIG_FILE"
measurespath = "$MOCK_DATA_DIR"
data_auto_update = False
measures_auto_update = False
EOF

# 2. Set up clean virtual environment
rm -rf "$TEST_ENV"
"$PYTHON_BIN" -m venv "$TEST_ENV"
"$TEST_ENV/bin/python" --version

pip_install_args=()
if [[ -n "$FIND_LINKS_DIR" ]]; then
    pip_install_args+=(--find-links "$FIND_LINKS_DIR")
fi
if [[ "$NO_INDEX" == true ]]; then
    pip_install_args+=(--no-index)
else
    "$TEST_ENV/bin/pip" install --upgrade pip
fi

# 3. Install standalone casatools
echo "Installing casatools standalone wheel..."
CASATOOLS_WHL=$(find "$WHEELHOUSE_DIR" -maxdepth 1 -name "casatools*.whl" | sort | head -n 1)
if [[ -z "$CASATOOLS_WHL" ]]; then
    echo "Error: No casatools wheel found in $WHEELHOUSE_DIR" >&2
    exit 1
fi
"$TEST_ENV/bin/pip" install ${pip_install_args[@]+"${pip_install_args[@]}"} "$CASATOOLS_WHL"

# 4. Install standalone casatasks (casatools is already satisfied, pulls matplotlib/scipy)
echo "Installing casatasks standalone wheel..."
CASATASKS_WHL=$(find "$WHEELHOUSE_DIR" -maxdepth 1 -name "casatasks*.whl" | sort | head -n 1)
if [[ -z "$CASATASKS_WHL" ]]; then
    echo "Error: No casatasks wheel found in $WHEELHOUSE_DIR" >&2
    exit 1
fi
"$TEST_ENV/bin/pip" install ${pip_install_args[@]+"${pip_install_args[@]}"} "$CASATASKS_WHL"

# 5. Verify standalone runtime import with zero casarundata download
# Clear Conda/library loader env vars so local pixi runs do not mask missing bundled libs.
env -u CONDA_PREFIX -u LD_LIBRARY_PATH -u DYLD_LIBRARY_PATH \
    CASASITECONFIG="$SITECONFIG_FILE" \
    "$TEST_ENV/bin/python" -c "
import casatools
print('✓ Standalone casatools verified, version:', casatools.version())
import casatasks
print('✓ Standalone casatasks imported successfully')
"
