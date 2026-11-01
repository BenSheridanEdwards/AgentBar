#!/usr/bin/env bash
# Points this checkout's git hooks at Scripts/git-hooks (pre-commit, pre-push).
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
git -C "${ROOT_DIR}" config core.hooksPath Scripts/git-hooks
echo "git hooks: core.hooksPath=Scripts/git-hooks"
