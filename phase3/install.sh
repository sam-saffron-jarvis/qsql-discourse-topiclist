#!/usr/bin/env bash
# Install only committed experiment sources. Never writes before verifier handoff.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
[[ -f VERIFY-DONE ]] || { echo 'Waiting for VERIFY-DONE; container unchanged.' >&2; exit 1; }
base=ba3bd0d0d47622cf8a9d216d1d935cf93aaec41d
checkout=${1:-../qsql-topiclist-core-p3}
qsql=${2:-../../source/qsql}
revision=$(cat phase3/QSQL_REV)
[[ $(git -C "$qsql" rev-parse topiclist) == "$revision" ]]
head=$(git -C "$checkout" rev-parse HEAD)
git -C "$checkout" merge-base --is-ancestor "$base" "$head"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The fixture already has both bases; bundles carry only local commits.
git -C "$checkout" bundle create "$work/discourse.bundle" "$base..HEAD"
git -C "$qsql" bundle create "$work/qsql.bundle" topiclist ^f1175a740c546ea8dd504e84a0c6027bb53a2403

tar -C "$work" -cf - discourse.bundle qsql.bundle |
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
    git -C "$qsql" fetch --no-tags "$stage/qsql.bundle" refs/heads/topiclist
    git -C "$qsql" switch topiclist 2>/dev/null || git -C "$qsql" switch -c topiclist FETCH_HEAD
    git -C "$qsql" merge --ff-only FETCH_HEAD
    [[ $(git -C "$qsql" rev-parse HEAD) == "$3" ]]
    printf "Discourse %s\nqsql %s\n" "$2" "$3"
  ' bash "$base" "$head" "$revision"
