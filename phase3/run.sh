#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
mode=${1:-all}
case "$mode" in stage|smoke|parity|zero-sql|regressions|timed|timed-tcp|all) ;; *) echo 'Usage: phase3/run.sh [stage|smoke|parity|zero-sql|regressions|timed|timed-tcp|all]' >&2; exit 2 ;; esac
[[ $# -le 1 ]] || exit 2
[[ -f VERIFY-DONE ]] || { echo 'Wait for VERIFY-DONE before changing the fixture container.' >&2; exit 1; }
umask 077

if [[ "$mode" == stage ]]; then
  files=(inventory.rb legacy.rb regressions.rb run.rb switch.rb delay_proxy.py tcp.sh)
  for file in "${files[@]}"; do
    if [[ "$file" == *.rb ]]; then ruby -cw "phase3/bench-plugin/$file"; fi
  done
  tar -C phase3/bench-plugin -cf - -- "${files[@]}" |
    bash phase1-exec.sh 'stage Phase 4 benchmark harness' -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
      set -euo pipefail
      umask 077
      cd plugins/discourse-qsql-bench
      mkdir -p phase4
      tar --no-same-owner -xf - -C phase4
    '
  exit
fi

bash phase1-exec.sh "Phase 4 $mode" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -euo pipefail
  dir=plugins/discourse-qsql-bench
  source "$dir/production.env"
  export DISCOURSE_DB_POOL=8
  export QSQL_RESTRICTED_CATEGORY_ID=11
  export QSQL_OUTPUT="$dir/phase4/results"
  # No subscriber or notification bridge in timed windows. The separate split
  # installs the bridge after the timer; gate processes use the default bridge.
  umask 077
  mkdir -p "$QSQL_OUTPUT"
  case "$1" in
    regressions)
      for case in ties hook shape; do
        bundle exec ruby bin/rails runner --skip-executor "$dir/phase4/run.rb" "regression-$case"
      done ;;
    timed|all) export QSQL_NOTIFICATIONS=0; exec bundle exec ruby bin/rails runner --skip-executor "$dir/phase4/run.rb" "$1" ;;
    timed-tcp) exec bash "$dir/phase4/tcp.sh" ;;
    *) exec bundle exec ruby bin/rails runner --skip-executor "$dir/phase4/run.rb" "$1" ;;
  esac
' bash "$mode"
