#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
for log in parity zero-sql regressions unix tcp; do
  while read -r id; do
    [[ -d "artifacts/phase4/$id" ]] || bash phase3/collect.sh "$id" </dev/null
    test -f "artifacts/phase4/$id/success.json"
  done < <(sed -n 's@.*artifacts: .*/@@p' "artifacts/phase4/$log.log")
done
