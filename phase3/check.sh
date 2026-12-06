#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
[[ $# == 0 ]] || { echo 'Usage: phase3/check.sh' >&2; exit 2; }
[[ -f VERIFY-DONE ]] || { echo 'Wait for VERIFY-DONE.' >&2; exit 1; }
bash phase1-exec.sh 'Phase 4 rake qsql:check:json' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -e
  source plugins/discourse-qsql-bench/production.env
  exec bundle exec rake qsql:check:json
'
