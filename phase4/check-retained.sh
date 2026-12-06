#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
expected=$(cat phase3/QSQL_REV)
files=(inventory.rb legacy.rb regressions.rb run.rb switch.rb delay_proxy.py tcp.sh)
local_sums=$(cd phase3/bench-plugin && sha256sum "${files[@]}")
container_sums=$(bash phase1-exec.sh 'verify fixture caps, TCP cleanup and staged harness' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -e
  dir=plugins/discourse-qsql-bench
  test -z "$(git status --porcelain --untracked-files=normal)"
  test "$(git -C "$dir/vendor/qsql-phase4" rev-parse HEAD)" = "$1"
  test -z "$(git -C "$dir/vendor/qsql-phase4" status --porcelain)"
  shift
  source "$dir/production.env"
  roles=$(psql -XAtw -d "$DISCOURSE_DB_NAME" -c "SELECT count(*) FROM pg_roles WHERE rolname ~ '\''^qsql_p4_[0-9a-f]{16}$'\''")
  test "$roles" = 0
  if pgrep -af "^python3 .*phase4/delay_proxy.py " >&2; then echo "Unexpected live delay proxy" >&2; exit 1; fi
  printf "cpu.max: %s\nmemory.max: %s\nTemporary roles left: %s\n" "$(cat /sys/fs/cgroup/cpu.max)" "$(cat /sys/fs/cgroup/memory.max)" "$roles" >&2
  cd "$dir/phase4"
  sha256sum "$@"
' bash "$expected" "${files[@]}")
test "$local_sums" = "$container_sums"
printf 'Staged Phase 4 overlay matches local hashes.\n'
