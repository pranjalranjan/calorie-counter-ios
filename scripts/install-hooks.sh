#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT=$(git rev-parse --show-toplevel)
chmod +x "$REPO_ROOT/.githooks/pre-commit"
git -C "$REPO_ROOT" config core.hooksPath .githooks

echo "Git pre-commit secret scanner installed (core.hooksPath = .githooks)."
if ! command -v gitleaks >/dev/null 2>&1; then
    echo "Optional tip: install gitleaks (brew install gitleaks) for even deeper local scanning."
fi
