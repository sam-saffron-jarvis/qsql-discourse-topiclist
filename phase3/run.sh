#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
mode=${1:-all}
case "$mode" in stage|smoke|parity|zero-sql|regressions|timed|retime|split|explain|experiments|prepared-workload|all) ;; *) echo 'Usage: phase3/run.sh [stage|smoke|parity|zero-sql|regressions|timed|retime|split|explain|experiments|prepared-workload|all]' >&2; exit 2 ;; esac
[[ $# -le 1 ]] || exit 2
[[ -f VERIFY-DONE ]] || { echo 'Wait for VERIFY-DONE before changing the fixture container.' >&2; exit 1; }
umask 077

if [[ "$mode" == stage ]]; then
  files=(explain.rb experiments.rb inventory.rb regressions.rb prepared_workload.rb run.rb switch.rb)
  for file in "${files[@]}"; do ruby -cw "phase3/bench-plugin/$file"; done
  tar -C phase3/bench-plugin -cf - -- "${files[@]}" |
    bash phase1-exec.sh 'stage Phase 3 benchmark harness' -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
      set -euo pipefail
      umask 077
      cd plugins/discourse-qsql-bench
      mkdir -p phase3
      tar --no-same-owner -xf - -C phase3
    '
  exit
fi

qsql_path=${QSQL_PHASE3_QSQL:-plugins/discourse-qsql-bench/vendor/qsql-phase3}
bash phase1-exec.sh "Phase 3 $mode" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  dir=plugins/discourse-qsql-bench
  source "$dir/production.env"
  qsql=$(realpath -e -- "$2")
  [[ -r "$qsql/lib/qsql.rb" ]]
  [[ ! "$qsql" =~ [[:space:]] ]]
  # The audit must retain the same PostgreSQL backend through every Rack request.
  if [[ "$1" == prepared-workload ]]; then export DISCOURSE_DB_POOL=1; fi
  if [[ -n "$3" ]]; then export QSQL_PHASE3_MAX_PREPARED="$3"; fi
  export QSQL_RESTRICTED_CATEGORY_ID=11
  export QSQL_OUTPUT="$dir/phase3/results"
  umask 077
  bundle exec bash -c '\''
    set -e
    export RUBYOPT="${RUBYOPT:+$RUBYOPT }-I$1/lib -rqsql"
    if [[ "$3" == regressions ]]; then
      # Separate processes so each modifier independently triggers its gate.
      for case in ties hook shape; do
        ruby bin/rails runner --skip-executor "$2/phase3/run.rb" "regression-$case"
      done
    else
      exec ruby bin/rails runner --skip-executor "$2/phase3/run.rb" "$3"
    fi
  '\'' bash "$qsql" "$dir" "$1"
' bash "$mode" "$qsql_path" "${QSQL_PHASE3_MAX_PREPARED:-}"
