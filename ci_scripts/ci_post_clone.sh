#!/bin/bash
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"
git submodule sync --recursive
git submodule update --init --recursive

export PATH="/opt/homebrew/bin:$PATH"
if ! command -v go >/dev/null; then
    brew install go
fi
