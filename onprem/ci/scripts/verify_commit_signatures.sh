#!/bin/sh
# verify_commit_signatures.sh <baseline-commit> <allowed-signers-file> [head]
#
# Fails unless every commit in baseline..head carries an SSH signature from a key
# in the allowed signers file. A merge commit (GitLab creates them unsigned) is
# accepted without a signature only when its tree is exactly the automatic merge
# of its two parents, so it cannot smuggle in content of its own.
set -eu
base=${1:?baseline commit missing (SIGNING_BASELINE)}
signers=${2:?allowed signers file missing (ALLOWED_SIGNERS)}
head=${3:-HEAD}
[ -s "$signers" ] || { echo "SIGNATURE-GATE-FAIL: allowed signers file is empty"; exit 1; }
git cat-file -e "$base^{commit}" 2>/dev/null || { echo "SIGNATURE-GATE-FAIL: baseline $base not in this clone"; exit 1; }
list=$(git rev-list --reverse "$base..$head")
bad=0 signed=0 merges=0
for c in $list; do
    if git -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$signers" verify-commit "$c" >/dev/null 2>&1; then
        signed=$((signed + 1))
        continue
    fi
    set -- $(git show -s --format=%P "$c")
    if [ $# -eq 2 ] && auto=$(git merge-tree --write-tree "$1" "$2" 2>/dev/null) &&
        [ "$auto" = "$(git rev-parse "$c^{tree}")" ]; then
        merges=$((merges + 1))
        continue
    fi
    echo "UNSIGNED or untrusted: $(git show -s --format='%h %an: %s' "$c")"
    bad=$((bad + 1))
done
echo "signed=$signed clean-merges=$merges rejected=$bad"
[ "$bad" -eq 0 ] || { echo "SIGNATURE-GATE-FAIL"; exit 1; }
echo "SIGNATURE-GATE-OK"
