#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
[[ $# == 0 ]] || { echo 'Usage: phase3/check.sh' >&2; exit 2; }
qsql_path=${QSQL_PHASE3_QSQL:-plugins/discourse-qsql-bench/vendor/qsql-phase3}
bash phase1-exec.sh 'Phase 3 qsql check --json' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  dir=plugins/discourse-qsql-bench
  source "$dir/production.env"
  qsql=$(realpath -e -- "$1")
  # Only standalone declarations, not the Rails-dependent orchestration.
  mapfile -t core < <(grep -rl --include="*.rb" -E "^[[:space:]]*extend Qsql::Queries" lib/topic_list_data | sort)
  mapfile -t plugin < <(find plugins -path "$dir" -prune -o -type f -name "*_queries.rb" \
    -exec grep -lE "^[[:space:]]*extend Qsql::Queries" {} + | sort)
  [[ ${#core[@]} -gt 0 && ${#plugin[@]} -gt 0 ]] || { echo "No standalone core or plugin Latest query declarations found" >&2; exit 1; }
  unset DATABASE_URL PGHOSTADDR PGSERVICE
  export PGHOST="$DISCOURSE_DB_SOCKET" PGDATABASE="$DISCOURSE_DB_NAME" PGUSER="$DISCOURSE_DB_USERNAME" PGPORT="${DISCOURSE_DB_PORT:-5432}"
  bundle exec ruby -I "$qsql/lib" "$qsql/exe/qsql" check --json "${core[@]}" "${plugin[@]}"
' bash "$qsql_path"
