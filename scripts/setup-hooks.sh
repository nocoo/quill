#!/bin/bash
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
chmod +x "$REPO_ROOT/.githooks/pre-commit" "$REPO_ROOT/.githooks/pre-push" \
         "$REPO_ROOT/scripts/pre-commit.sh" "$REPO_ROOT/scripts/pre-push.sh" \
         "$REPO_ROOT/scripts/check-coverage.sh" "$REPO_ROOT/scripts/test-e2e.sh" \
         "$REPO_ROOT/scripts/build.sh" "$REPO_ROOT/scripts/bump-version.sh"
git -C "$REPO_ROOT" config core.hooksPath .githooks
echo "Configured core.hooksPath=.githooks"
