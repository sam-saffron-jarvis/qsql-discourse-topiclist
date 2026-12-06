#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
# Keep staging, temporary commit, all tests and restoration under one lease.
tar -C verify3 -cf - scratch.patch scratch_parity.rb capture.rb observe.rb perturb.rb |
  bash phase1-exec.sh 'verify3 scratch plugin, checks and restore' -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -euo pipefail
  umask 077
  base=7eac4117acc644e5ab87259c508f6d95eebb65fb
  branch=qsql-topic-list
  dir=plugins/discourse-qsql-bench
  [[ $(git branch --show-current) == "$branch" && $(git rev-parse HEAD) == "$base" ]]
  [[ -z $(git status --porcelain --untracked-files=all) ]]
  before_tree=$(git rev-parse HEAD^{tree})
  echo "base=$base tree=$before_tree"
  scratch=""
  applied=0
  cleanup() {
    rc=$?
    trap - EXIT
    set +e
    if [[ -n "$scratch" ]]; then
      if [[ $(git rev-parse HEAD) != "$scratch" || -n $(git status --porcelain --untracked-files=all) ]]; then
        echo "Refusing to reset an unexpected or dirty checkout" >&2; exit 90
      fi
      git reset --hard "$base" || exit 91
    elif [[ $applied == 1 ]]; then
      git apply --reverse --index "$dir/verify3/scratch.patch" || exit 92
    fi
    [[ $(git branch --show-current) == "$branch" && $(git rev-parse HEAD) == "$base" && $(git rev-parse HEAD^{tree}) == "$before_tree" ]] || exit 93
    [[ -z $(git status --porcelain --untracked-files=all) ]] || exit 94
    [[ ! -e plugins/discourse-post-voting/lib/post_voting/latest_queries.rb ]] || exit 95
    git diff --check || exit 96
    echo "restored branch=$branch HEAD=$(git rev-parse HEAD) tree=$(git rev-parse HEAD^{tree}) status=clean"
    exit "$rc"
  }
  trap cleanup EXIT
  trap '\''exit 130'\'' INT
  trap '\''exit 143'\'' TERM HUP
  tar --no-same-owner -xf - -C "$dir/verify3"
  git apply --check --index "$dir/verify3/scratch.patch"
  git apply --index "$dir/verify3/scratch.patch"
  applied=1
  while read -r rubyfile; do ruby -cw "$rubyfile"; done < <(git diff --cached --name-only)
  git -c user.name="Independent Verify3" -c user.email="verify3@localhost" commit -m "Scratch: exercise a native Post Voting topic-list field"
  scratch=$(git rev-parse HEAD)
  [[ $(git rev-parse HEAD^) == "$base" ]]
  echo "scratch=$scratch"
  source "$dir/production.env"
  qsql=$(realpath -e "$dir/vendor/qsql-phase3")
  # Exact phase3/check.sh inner command under the same scratch lease.
  files=$(git grep -l -E "^[[:space:]]*extend Qsql::Queries" -- "lib/topic_list_data/*_queries.rb" "plugins/**/*_queries.rb")
  unset DATABASE_URL PGHOSTADDR PGSERVICE
  export PGHOST="$DISCOURSE_DB_SOCKET" PGDATABASE="$DISCOURSE_DB_NAME" PGUSER="$DISCOURSE_DB_USERNAME" PGPORT="${DISCOURSE_DB_PORT:-5432}"
  bundle exec ruby -I "$qsql/lib" "$qsql/exe/qsql" check --json $(printf "%s\n" "$files") > "$dir/verify3/scratch-check.json"
  ruby -rjson -e '\''r = JSON.parse(File.read(ARGV[0])); p r.group_by { |x| x.fetch("status") }.transform_values(&:length); match = r.find { |x| x.fetch("name") == "PostVoting::LatestQueries::TitleLengths" }; abort "Scratch query did not check cleanly" unless match && match.fetch("status") == "ok"; p match.slice("name", "status", "columns")'\'' "$dir/verify3/scratch-check.json"
  export QSQL_RESTRICTED_CATEGORY_ID=11 QSQL_OUTPUT="$dir/phase3/results"
  set +e
  # Exact parity runner from the AGENTS.md command, plus the independent gate.
  bundle exec bash -c '\''export RUBYOPT="${RUBYOPT:+$RUBYOPT }-I$1/lib -rqsql"; exec ruby bin/rails runner --skip-executor "$2/verify3/scratch_parity.rb" parity'\'' bash "$qsql" "$dir"
  author_rc=$?
  echo "documented_parity_exit=$author_rc"
  export QSQL_PASSWORD=${QSQL_PASSWORD:-$(sed -n '\''s/^  DEFAULT_PASSWORD = "\(.*\)"$/\1/p'\'' "$dir/bench.rb")}
  bundle exec bash -c '\''export RUBYOPT="${RUBYOPT:+$RUBYOPT }-I$1/lib -rqsql"; exec ruby bin/rails runner --skip-executor "$2/verify3/capture.rb" scratch'\'' bash "$qsql" "$dir"
  verifier_rc=$?
  echo "independent_parity_and_work_exit=$verifier_rc"
  exit "$((author_rc != 0 || verifier_rc != 0))"
'
