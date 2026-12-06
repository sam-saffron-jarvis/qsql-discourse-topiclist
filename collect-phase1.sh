#!/usr/bin/env bash
set -euo pipefail
umask 077
mkdir -p artifacts
bash phase1-exec.sh 'collect benchmark evidence and fixture manifest' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  cd plugins/discourse-qsql-bench
  tar -czf - setup.json fixtures.json migrate.log seed.log results
' > artifacts/phase1.tar.gz
tar -xzf artifacts/phase1.tar.gz -C artifacts
