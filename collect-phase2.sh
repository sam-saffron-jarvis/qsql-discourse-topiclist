#!/usr/bin/env bash
set -euo pipefail
umask 077
run=$1
[[ "$run" =~ ^(smoke|parity|inventory|timed|all)-[0-9]{8}-[0-9]+-[a-z0-9]+$ ]] || exit 2
mkdir -p artifacts/phase2
bash phase1-exec.sh 'export Phase 2 measurements and actual byte diffs' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  cd plugins/discourse-qsql-bench/phase2/results
  tar -czf - "$1"
' bash "$run" > "artifacts/phase2/$run.tar.gz"
tar -xzf "artifacts/phase2/$run.tar.gz" -C artifacts/phase2
