#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
umask 077
checkout=phase3/phase4-worktree
root=$PWD
base=ba3bd0d0d47622cf8a9d216d1d935cf93aaec41d
stage=$(mktemp -d "$root/phase3/export-worktree.XXXXXX")
trap 'rm -rf "$stage"' EXIT
bash phase1-exec.sh 'export the committed native Latest branch' -u discourse -w /var/www/discourse qsql-topiclist bash -lc 'git bundle create - qsql-topic-list ^ba3bd0d0d4' > "$stage/discourse.bundle"
git -C "$checkout" fetch --no-tags "$stage/discourse.bundle" qsql-topic-list
head=$(git -C "$checkout" rev-parse FETCH_HEAD)
git -C "$checkout" merge-base --is-ancestor d176082b99 "$head"
git -C "$checkout" diff --check d176082b99 "$head"
git -C "$checkout" format-patch --output-directory "$stage/patches" "$base..$head"
git clone --quiet --shared --no-checkout "$checkout" "$stage/replay"
git -C "$stage/replay" switch --quiet --detach "$base"
git -C "$stage/replay" -c user.name=Jarvis -c user.email=jarvis@example.invalid am "$stage"/patches/*.patch
replayed=$(git -C "$stage/replay" rev-parse 'HEAD^{tree}')
expected=$(git -C "$checkout" rev-parse "$head^{tree}")
test "$replayed" = "$expected"
# Replace only the owned numbered patch set when its replay has passed.
find phase3/patches -maxdepth 1 -name '[0-9][0-9][0-9][0-9]-*.patch' -delete
cp "$stage"/patches/*.patch phase3/patches/
git -C "$checkout" update-ref refs/heads/phase4-verified "$head"
printf 'Container head %s\nReplayed tree %s\nNumbered patches %s\n' "$head" "$replayed" "$(find phase3/patches -name '*.patch' | wc -l)"
git -C "$checkout" diff -w --shortstat d176082b99 "$head"
git -C "$checkout" diff -w --shortstat d176082b99 "$head" -- . ':!spec' ':!**/*.md'
