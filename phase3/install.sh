#!/usr/bin/env bash
# Install only committed experiment sources. Never writes before verifier handoff.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
[[ -f VERIFY-DONE ]] || { echo 'Waiting for VERIFY-DONE; container unchanged.' >&2; exit 1; }
base=ba3bd0d0d47622cf8a9d216d1d935cf93aaec41d
checkout=${1:-../qsql-topiclist-core-p3}
[[ $# -le 1 ]] || { echo "Usage: phase3/install.sh [DISCOURSE_WORKTREE]" >&2; exit 2; }
revision=$(cat phase3/QSQL_REV)
head=$(git -C "$checkout" rev-parse HEAD)
git -C "$checkout" merge-base --is-ancestor "$base" "$head"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The fixture already has the Discourse base; the bundle carries only local commits.
git -C "$checkout" bundle create "$work/discourse.bundle" "$base..HEAD"

tar -C "$work" -cf - discourse.bundle |
  bash phase1-exec.sh 'install pinned Phase 3 sources' -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
    set -euo pipefail
    dir=$PWD/plugins/discourse-qsql-bench
    stage=$(mktemp -d "$dir/install.XXXXXX")
    trap '\''rm -rf "$stage"'\'' EXIT
    tar --no-same-owner -xf - -C "$stage"
    git diff --quiet && git diff --cached --quiet
    if [[ $(git branch --show-current) != qsql-topic-list ]]; then
      [[ $(git rev-parse HEAD) == "$1" ]]
    fi
    git fetch --no-tags "$stage/discourse.bundle" HEAD
    [[ $(git rev-parse FETCH_HEAD) == "$2" ]]
    git switch qsql-topic-list 2>/dev/null || git switch -c qsql-topic-list
    git merge --ff-only FETCH_HEAD
    [[ $(git rev-parse HEAD) == "$2" ]]
    qsql=$dir/vendor/qsql-phase3
    if [[ ! -d "$qsql/.git" ]]; then
      git clone --no-hardlinks --no-checkout "$dir/vendor/qsql" "$qsql"
    fi
    git -C "$qsql" diff --quiet && git -C "$qsql" diff --cached --quiet
    git -C "$qsql" fetch --no-tags https://github.com/sam-saffron-jarvis/qsql.git "$3"
    [[ $(git -C "$qsql" rev-parse FETCH_HEAD) == "$3" ]]
    git -C "$qsql" switch --detach "$3"
    [[ $(git -C "$qsql" rev-parse HEAD) == "$3" ]]
    printf "Discourse %s\nqsql %s\n" "$2" "$3"
  ' bash "$base" "$head" "$revision"
