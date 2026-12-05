#!/usr/bin/env bash
# The commit signature gate against a throwaway repository: signed passes;
# unsigned, wrong key and a merge with smuggled content fail.
set -euo pipefail
GATE=$(cd "$(dirname "$0")/.." && pwd)/ci/scripts/verify_commit_signatures.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME=$T GIT_CONFIG_NOSYSTEM=1
ssh-keygen -q -t ed25519 -N '' -f "$T/good" && ssh-keygen -q -t ed25519 -N '' -f "$T/other"
echo "dev@lab.local $(cat "$T/good.pub")" > "$T/signers"
git init -q -b main "$T/r"; cd "$T/r"
git config user.name dev; git config user.email dev@lab.local; git config gpg.format ssh
commit() { echo "$1" > "$1"; git add "$1"; git commit -q "${@:2}" -m "$1"; }
signed() { git -c user.signingkey="$T/good" commit -q -S "$@"; }
commit base; BASE=$(git rev-parse HEAD)
gate() { sh "$GATE" "$BASE" "$T/signers" >/dev/null; }
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; exit 1; }
reset() { git checkout -q -f main; git reset -q --hard "$BASE"; }

echo a > a; git add a; signed -m a; gate && pass "signed commit accepted" || fail signed
commit b --no-gpg-sign; gate && fail "unsigned accepted" || pass "unsigned commit rejected"
reset; echo c > c; git add c; git -c user.signingkey="$T/other" commit -q -S -m c
gate && fail "unknown key accepted" || pass "unknown key rejected"
reset; git checkout -q -B side; echo s > s; git add s; signed -m s
git checkout -q main; echo m > m; git add m; signed -m m
git merge -q --no-ff --no-gpg-sign side -m merge; gate && pass "clean unsigned merge accepted" || fail merge
echo evil > evil; git add evil; git commit -q --amend --no-gpg-sign --no-edit
gate && fail "smuggling merge accepted" || pass "merge with extra content rejected"
