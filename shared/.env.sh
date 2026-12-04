#!/bin/bash
# Main environment loader - sources all shared configuration files
# Source this file from your .bashrc or .zshrc

# Get the directory where this script is located (works with symlinks)
SCRIPT_PATH="${BASH_SOURCE[0]:-${(%):-%x}}"
if [ -L "$SCRIPT_PATH" ]; then
    SCRIPT_PATH="$(readlink -f "$SCRIPT_PATH")"
fi
SHARED_DIR="$(dirname "$SCRIPT_PATH")"

# Export DOTFILES as the parent of SHARED_DIR for universal access
export DOTFILES="$(dirname "$SHARED_DIR")"

# Function to safely source a file if it exists
source_if_exists() {
    if [ -f "$1" ]; then
        # shellcheck disable=SC1090
        source "$1"
    fi
}

# Load exports first (environment variables)
source_if_exists "$SHARED_DIR/.exports"

# Load functions next (may be used in aliases)
source_if_exists "$SHARED_DIR/.functions"

# Load aliases last
source_if_exists "$SHARED_DIR/.aliases"

# Load local overrides if they exist (not tracked by git)
source_if_exists "$SHARED_DIR/.local"

source_if_exists "$SHARED_DIR/bin"

# Make shared directory available for other scripts
export DOTFILES_SHARED_DIR="$SHARED_DIR"
