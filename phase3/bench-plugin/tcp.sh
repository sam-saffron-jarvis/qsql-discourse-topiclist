#!/usr/bin/env bash
set -euo pipefail
umask 077
dir=plugins/discourse-qsql-bench/phase4
work=$(mktemp -d)
clean() {
  if [[ -n ${proxy:-} ]]; then kill "$proxy" 2>/dev/null || true; wait "$proxy" 2>/dev/null || true; fi
  if [[ -n ${role:-} ]]; then
    env -u PGPASSWORD -u PGOPTIONS psql -Xq -w -v ON_ERROR_STOP=1 -d "$DISCOURSE_DB_NAME" -c "DROP ROLE IF EXISTS $role"
  fi
  rm -rf "$work"
}
trap clean EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# A disposable login inherits the fixture role; no change to pg_hba.conf, the
# primary login password or fixture privileges. SET ROLE preserves user identity.
role="qsql_p4_$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
password=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
printf "CREATE ROLE %s LOGIN PASSWORD '%s' IN ROLE %s;\n" "$role" "$password" "$DISCOURSE_DB_USERNAME" |
  psql -Xq -w -v ON_ERROR_STOP=1 -d "$DISCOURSE_DB_NAME"
export PGPASSWORD=$password PGOPTIONS="-c role=$DISCOURSE_DB_USERNAME" PGSSLMODE=disable PGGSSENCMODE=disable
unset password
export DISCOURSE_DB_USERNAME=$role
server_port=${DISCOURSE_DB_PORT:-5432}
python3 "$dir/delay_proxy.py" "$server_port" 0.3 "$work/ready" &
proxy=$!
for i in {1..100}; do [[ -s "$work/ready" ]] && break; kill -0 "$proxy"; sleep .02; done
read -r proxy_port < "$work/ready"
export DISCOURSE_DB_PORT=$proxy_port DISCOURSE_DB_HOST=127.0.0.1 DISCOURSE_DB_SOCKET=
export QSQL_TRANSPORT=tcp-rtt QSQL_RTT_EVIDENCE="$work/rtt.json" QSQL_NOTIFICATIONS=0
bundle exec ruby -rpg -rjson -e '
  direct, proxy = ARGV.map do |port|
    PG.connect(host: "127.0.0.1", port:, dbname: ENV.fetch("DISCOURSE_DB_NAME"),
               user: ENV.fetch("DISCOURSE_DB_USERNAME"), connect_timeout: 3)
  end
  transport = proxy.exec("SELECT inet_server_addr()::text, inet_client_addr()::text, current_user").values.first
  connections = { direct: direct, proxy: proxy }
  measure = ->(pg) do
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
    pg.exec("SELECT 1").clear
    Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - start
  end
  100.times { connections.each_value { |pg| measure.call(pg) } }
  samples = connections.transform_values { [] }
  500.times do |i|
    keys = connections.keys
    keys.reverse! if i.odd?
    keys.each { |key| samples.fetch(key) << measure.call(connections.fetch(key)) }
  end
  File.write(ENV.fetch("QSQL_RTT_EVIDENCE"), JSON.pretty_generate(configured_added_rtt_ms: 0.3,
    server_addr: transport[0], client_addr: transport[1], samples_ns: samples))
' "$server_port" "$proxy_port"
bundle exec ruby bin/rails runner --skip-executor "$dir/run.rb" timed
