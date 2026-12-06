#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
case ${1:-} in
  stage)
    for path in verify/*.rb; do ruby -cw "$path"; done
    tar -cf - verify/*.rb | bash phase1-exec.sh 'stage independent verifier' -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc 'set -e; cd plugins/discourse-qsql-bench; umask 077; tar -xf -; for path in verify/*.rb; do ruby -cw "$path"; done'
    ;;
  run)
    mode=${2:?smoke or full}
    id=${3:?new run id}
    [[ $mode == smoke || $mode == full ]]
    [[ $id =~ ^[a-z0-9-]+$ ]]
    mkdir -p artifacts/verify
    bash phase1-exec.sh "independent verification $id" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
      set -eo pipefail
      d=plugins/discourse-qsql-bench
      source "$d/production.env"
      umask 077
      bundle exec rails runner --skip-executor "$d/verify/run.rb" "$1" "$d/verify/results/$2"
    ' bash "$mode" "$id" 2>&1 | tee "artifacts/verify/$id.log"
    ;;
  collect)
    id=${2:?run id}
    [[ $id =~ ^[a-z0-9-]+$ ]]
    umask 077
    bash phase1-exec.sh "collect verification $id" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
      set -e
      cd plugins/discourse-qsql-bench/verify/results
      tar -czf - -- "$1"
    ' bash "$id" > "artifacts/verify/$id.tar.gz"
    tar -xzf "artifacts/verify/$id.tar.gz" -C artifacts/verify
    ;;
  *) exit 2 ;;
esac
