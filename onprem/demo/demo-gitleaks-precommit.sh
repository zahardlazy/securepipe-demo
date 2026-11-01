#!/usr/bin/env bash
# Demo: Gitleaks (8.30.1, repo .gitleaks.toml) blocks a randomly generated fake
# AWS key (AKIA + 16 chars [A-Z2-7]). PASS = the commit is blocked. Nothing is
# committed; the scratch file is removed and unstaged afterwards.
set -euo pipefail
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
command -v gitleaks >/dev/null 2>&1 || { echo "FAIL: gitleaks not in PATH"; exit 1; }
KEY="AKIA$(tr -dc "A-Z2-7" < /dev/urandom | head -c 16 || true)"
F=".gitleaks-demo-$$"
cleanup() { rm -f "$F"; git reset -q HEAD -- "$F" >/dev/null 2>&1 || true; }
trap cleanup EXIT
printf 'aws_access_key_id = "%s"\n' "$KEY" > "$F"
git add "$F" >/dev/null
if [ -x .git/hooks/pre-commit ]; then
  if git commit -q -m "demo: fake key (must be blocked)" >/dev/null 2>&1; then
    echo "FAIL: commit went through - hook did not block the key"
    git reset -q --soft HEAD~1 >/dev/null
    exit 1
  fi
  echo "PASS: pre-commit blocked the commit with a random AKIA key"
else
  if gitleaks git --staged -c .gitleaks.toml --no-banner --redact --exit-code 1 >/dev/null 2>&1; then
    echo "FAIL: gitleaks did not detect the random AKIA key"
    exit 1
  fi
  echo "PASS: gitleaks detected the random AKIA key in the staged content (no pre-commit hook installed)"
fi
