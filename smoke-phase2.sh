#!/usr/bin/env bash
set -euo pipefail
bash stage-phase2.sh "$@"
bash phase1-exec.sh 'smoke real cookie request on all roles' -u discourse -w /var/www/discourse qsql-topiclist bash -lc 'set -eo pipefail; dir=plugins/discourse-qsql-bench; source "$dir/production.env"; for user in qsql_viewer qsql_steward qsql_newcomer; do bundle exec rails runner --skip-executor "$dir/phase2/smoke.rb" "$user" > "$dir/phase2/$user-smoke.log" 2>&1 || { cat "$dir/phase2/$user-smoke.log"; exit 1; }; cat "$dir/phase2/$user-smoke.log"; done'
