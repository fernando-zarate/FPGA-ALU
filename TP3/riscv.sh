#!/usr/bin/env bash
set -euo pipefail

# Run the TP3 RISC-V TUI, following the setup and launch commands in README.md.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
HOST_DIR="$SCRIPT_DIR/host"
VENV_DIR="$HOST_DIR/.venv"

if ! command -v python3 >/dev/null 2>&1; then
    echo "Error: python3 is required but was not found in PATH." >&2
    exit 1
fi

if [[ ! -d "$VENV_DIR" ]]; then
    echo "Creating virtual environment at $VENV_DIR ..."
    python3 -m venv "$VENV_DIR"
fi

# shellcheck source=/dev/null
source "$VENV_DIR/bin/activate"

if ! python -m pip show tp3-riscv-tui >/dev/null 2>&1; then
    echo "Installing the TUI package..."
    python -m pip install -e "$HOST_DIR"
else
    echo "TUI package is already installed; skipping installation."
fi

echo "Starting RISC-V TUI on /dev/ttyUSB1..."
cd "$HOST_DIR"
python -m riscv_tui --port /dev/ttyUSB1 --allow-hardware-upload
