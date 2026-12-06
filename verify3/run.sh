#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
mode=${1:?smoke, full, edge, scratch, or collect}
if [[ $mode == collect ]]; then
  run=${2:?run name}
  [[ $run =~ ^v3-(smoke|full|scratch|edge)-[0-9]+$ ]]
  bash phase1-exec.sh 'collect independent verify3 artifacts' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
    set -e; cd plugins/discourse-qsql-bench/verify3; tar -cf - -- "$1"
  ' bash "$run" | tar -xf - -C artifacts/verify3
  exit
fi
[[ $mode == smoke || $mode == full || $mode == scratch || $mode == edge ]]
files=(capture.rb observe.rb perturb.rb)
for file in "${files[@]}"; do ruby -cw "verify3/$file" >&2; done
tar -C verify3 -cf - -- "${files[@]}" |
  bash phase1-exec.sh "independent verify3 $mode" -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
    set -eo pipefail
    umask 077
    dir=plugins/discourse-qsql-bench
    mkdir -p "$dir/verify3"
    tar --no-same-owner -xf - -C "$dir/verify3"
    source "$dir/production.env"
    qsql=$(realpath -e "$dir/vendor/qsql-phase3")
    export QSQL_PASSWORD=${QSQL_PASSWORD:-$(sed -n '\''s/^  DEFAULT_PASSWORD = "\(.*\)"$/\1/p'\'' "$dir/bench.rb")}
    [[ -n $QSQL_PASSWORD ]]
    bundle exec bash -c '\''
      set -e
      export RUBYOPT="${RUBYOPT:+$RUBYOPT }-I$1/lib -rqsql"
      exec ruby bin/rails runner --skip-executor "$2/verify3/capture.rb" "$3"
    '\'' bash "$qsql" "$dir" "$1"
  ' bash "$mode"
