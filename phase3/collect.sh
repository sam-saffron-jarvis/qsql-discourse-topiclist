#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
umask 077
run=${1:-}
[[ $# == 1 && "$run" =~ ^(smoke|parity|zero-sql|regression-ties|regression-hook|regression-shape|timed|retime|split|explain|experiments|prepared-workload|all)-[0-9]{8}-[0-9]+-[a-z0-9]+$ ]] || {
  echo 'Usage: phase3/collect.sh RUN-BASENAME (from the runner artifacts line)' >&2
  exit 2
}
mkdir -p artifacts/phase3
[[ ! -e "artifacts/phase3/$run" ]] || { echo "Run already exists locally: $run" >&2; exit 1; }
# Don't leave a compressed archive in the Git tree: it would bypass the raw
# SQL ignore rules. The SQL JSONL itself is private, even though it is ignored.
bash phase1-exec.sh "collect Phase 3 $run" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -e
  cd plugins/discourse-qsql-bench/phase3/results
  tar -czf - -- "$1"
' bash "$run" | tar --keep-old-files --no-same-owner -xzf - -C artifacts/phase3
printf 'Collected artifacts/phase3/%s (keep raw SQL private)\n' "$run"
