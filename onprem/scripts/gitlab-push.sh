#!/usr/bin/env bash
# Publish a branch to the on-prem GitLab.
#
# The PAT must not end up in the remote URL (it would be written to .git/config
# and shown by `git remote -v`), in a credential store on disk, or in the git
# process argument list (readable through /proc by anything running as this
# user). Git's http backend already has a channel for this: it invokes
# GIT_ASKPASS once for the username and once for the password. The helper below
# is created 0700 in a temp dir, reads the token from a 0600 file, and prints it
# only on the pipe back to git.
#
# Usage: gitlab-push.sh <branch> [--dry-run]
#   GITLAB_URL / REMOTE / REPO / PAT_FILE override the lab defaults.
set -euo pipefail

REPO="${REPO:-$HOME/securepipe-demo}"
REMOTE="${REMOTE:-gitlab}"
BRANCH="${1:?usage: gitlab-push.sh <branch> [--dry-run]}"
DRY_RUN=0
[ "${2:-}" = "--dry-run" ] && DRY_RUN=1

PAT_FILE="${GITLAB_PAT_FILE:-$HOME/secrets/gitlab-pat}"
[ -f "$PAT_FILE" ] || { echo "ERROR: $PAT_FILE not found" >&2; exit 1; }
perm="$(stat -c '%a' "$PAT_FILE")"
[ "$perm" = "600" ] || echo "WARN: $PAT_FILE is mode $perm, expected 600" >&2

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
umask 077
cat > "$WORK/askpass.sh" <<'HELPER'
#!/usr/bin/env bash
case "$1" in
    *sername*) printf 'oauth2\n' ;;
    *assword*) printf '%s\n' "$(<"$GITLAB_PAT_FILE")" ;;
    *)         exit 1 ;;
esac
HELPER
chmod 700 "$WORK/askpass.sh"

cd "$REPO"
args=(push "$REMOTE" "$BRANCH")
[ "$DRY_RUN" = 1 ] && args+=(--dry-run)

GITLAB_PAT_FILE="$PAT_FILE" GIT_ASKPASS="$WORK/askpass.sh" GIT_TERMINAL_PROMPT=0 \
    timeout "${GIT_PUSH_TIMEOUT:-90}" git "${args[@]}" 2>&1 | sed -E 's#https://[^@/]+@#https://<red>@#g'
