# Standalone Wheels & Pip Repository

When you first compile `casatools`, the resulting wheel links to dynamic libraries inside your Conda or Pixi environment (`libgfortran`, `libfftw3`, `libomp`, etc.).

To distribute wheels that install cleanly on any system without requiring Conda or Pixi, [`build-scripts/repair-wheels.sh`](https://github.com/r-xue/casa6-dev/blob/main/build-scripts/repair-wheels.sh) (invoked both by CI and locally via Pixi) repairs and bundles those libraries into `wheelhouse/`.

---

## 1. How Wheel Bundling Works

- **Linux (`auditwheel`)**:
    - Copies required shared C/C++ libraries into a `casatools.libs/` directory inside the wheel.
    - Leaves `libcuda.so.1` out so the wheel uses the host system's real NVIDIA driver when available.
    - Creates a `manylinux_2_28_x86_64` compatibility alias so standard pip on RHEL 8 / Rocky 8 can install it (disable with `--no-rhel8-alias`).
- **macOS (`delocate`)**:
    - Vendors all dynamic libraries into `casatools.dylibs/`.
    - Rewrites library load paths (`rpath`) so the wheel works on macOS 14+ without system dependencies.

### Building Relocatable Wheels Locally

After building `casatools` and `casatasks` (for example with `build-all`), bundle and verify the standalone wheels locally using the same environment:

```bash
# Bundle shared libraries into wheelhouse/ and verify imports in a clean venv
pixi run -e linux-dev repair-wheels --verify

# Or for GPU builds:
pixi run --platform linux-64-cuda -e linux-gpu repair-wheels --verify
```

Common options for `build-scripts/repair-wheels.sh`:

- `--verify`: Runs `build-scripts/verify-wheels.sh` after repair (before creating the RHEL 8 alias).
- `--conda-prefix <path>`: Supplies `$CONDA_PREFIX` when invoking `repair-wheels.sh` outside `pixi run`.
- `--python <path>` / `--verify-python <path>`: Selects the Python executable used to create the repair-tools or verification venv.
- `--isolated-tools-env`: Always installs `auditwheel`/`patchelf` or `delocate` into a temporary venv from PyPI (used by CI), skipping pre-installed tools on `PATH`.
- `--find-links <dir>` / `--no-index`: Forwarded to `verify-wheels.sh` when `--verify` is passed (also accepted directly by `build-scripts/verify-wheels.sh`).
- `--clean-build`: Removes `src/casa6/*/build` directories before repair (used in CI to save disk space; off by default locally).

### Tooling Sources & Container Prerequisites

| Component | Source | Notes for Containers & Offline Environments |
| :--- | :--- | :--- |
| Compilers, CMake, Ninja, `sed`, `coreutils`, Python, C++ libs | **Pixi (`conda-forge`)** | Self-contained in `.pixi/envs/`. |
| `auditwheel` + `patchelf` (Linux) / `delocate` (macOS) | **Pre-installed (`$CONDA_PREFIX/bin` / `PATH`) or PyPI (`$TMPDIR/casa6-repair-tools-<uid>`)** | `repair-wheels.sh` uses tools on `PATH`/`$CONDA_PREFIX/bin` automatically if present; otherwise it creates a temporary venv via `pip install` (unless `--isolated-tools-env` is passed). |
| `ldd` (Linux) / `otool` & `install_name_tool` (macOS) | **Host OS** | Linux containers must be `glibc`-based (e.g., Ubuntu, Debian, Rocky) with `ldd`, `bash`, `git`, and `curl`. Alpine (`musl`) is unsupported for `manylinux` builds. |
| `casatools`/`casatasks` Python deps in `verify-wheels.sh` | **PyPI or local wheel cache** | `verify-wheels.sh` installs `numpy`, `casaconfig`, `matplotlib`, and `scipy` into `$TMPDIR/casa6-clean-test-<uid>`; pass `--no-index --find-links <dir>` for offline container runs. |

If you want `auditwheel`, `patchelf`, or `delocate` locked directly inside your container's Pixi environment instead of fetched at runtime, add a dedicated feature in `pixi.toml` and run `pixi lock` to update `pixi.lock` before building the container image.

---

## 2. The Pip Repository (`/simple/`)

Every nightly build runs [`build-scripts/build_pip_index.py`](https://github.com/r-xue/casa6-dev/blob/main/build-scripts/build_pip_index.py) to generate a standard [PEP 503](https://peps.python.org/pep-0503/) repository hosted on GitHub Pages:

- **Repository index**: `https://www.magclouds.org/casa6-dev/simple/` (mirror of `https://r-xue.github.io/casa6-dev/simple/`)
- Direct wheel links point to GitHub Release assets with SHA256 integrity hashes.

---

## 3. How to Install

=== "Using standard pip"
    ```bash
    pip install --extra-index-url https://www.magclouds.org/casa6-dev/simple/ casatools casatasks
    ```

=== "Using Pixi"
    Add this to your `pixi.toml`:
    ```toml
    [dependencies]
    python = "3.12.*"  # or 3.13.*, 3.14.*

    [pypi-dependencies]
    casatools = { version = ">=6.8.0", index = "https://www.magclouds.org/casa6-dev/simple" }
    casatasks = { version = ">=6.8.0", index = "https://www.magclouds.org/casa6-dev/simple" }
    casashell = { version = ">=6.7.6", index = "https://casa-pip.nrao.edu/repository/pypi-group/simple" }
    ```

=== "Using uv"
    ```bash
    uv pip install --extra-index-url https://www.magclouds.org/casa6-dev/simple/ casatools casatasks
    ```
