#!/usr/bin/env bash
set -euo pipefail
for f in "$@"; do
  [[ "$f" =~ ^(phase2/[A-Za-z0-9_\.\-]+|bench\.rb)$ ]] || { echo "Bad fixture file" >&2; exit 2; }
  bash phase1-exec.sh "upload $f" -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc "cat > plugins/discourse-qsql-bench/$f" < "$f"
done
