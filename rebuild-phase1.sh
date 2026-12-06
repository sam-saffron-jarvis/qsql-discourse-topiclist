#!/usr/bin/env bash
set -euo pipefail
# Run from this workspace with the owning Jarvis session. The destructive path
# touches only the benchmark database and its three explicitly reserved Redis DBs.
for f in production.env plugin.rb seed.rb; do
  bash phase1-exec.sh "upload $f" -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc "cat > plugins/discourse-qsql-bench/$f" < "$f"
done
bash phase1-exec.sh 'rebuild dedicated fixture and seed' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  dir=plugins/discourse-qsql-bench
  source "$dir/production.env"
  test "$DISCOURSE_DB_NAME" = discourse_qsql_production
  test "$DISCOURSE_REDIS_DB" = 9
  test "$DISCOURSE_MESSAGE_BUS_REDIS_DB" = 11
  for i in 9 10 11; do redis-cli -n "$i" FLUSHDB >/dev/null; done
  dropdb --if-exists "$DISCOURSE_DB_NAME"
  createdb "$DISCOURSE_DB_NAME"
  bin/rake db:migrate > "$dir/migrate.log" 2>&1 || { tail -60 "$dir/migrate.log"; exit 1; }
  bundle exec rails runner --skip-executor "$dir/seed.rb" > "$dir/seed.log" 2>&1 || { head -28 "$dir/seed.log"; tail -15 "$dir/seed.log"; exit 1; }
  tail -70 "$dir/seed.log"
'
