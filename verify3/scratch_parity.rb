# frozen_string_literal: true

# Run the documented gate unchanged. Only the artificial in-process source IP
# used during login differs from the exhausted shared fixture IP. Latest, auth
# middleware and rate limiting remain unchanged; no limiter keys are removed.
# bench.rb's library mode expects the frozen adapter to be loaded first.
$LOADED_FEATURES << File.expand_path("../vendor/qsql/lib/qsql.rb", __dir__)
require_relative "../phase2/adapter"
require_relative "../bench"

token_ids = []
login_ip = "127.0.0.34"
wrapper = Module.new do
  define_method(:login!) do
    user_id = User.find_by!(username: @username).id
    before = UserAuthToken.where(user_id:).pluck(:id)
    previous_ip = @ip
    @ip = login_ip
    super()
  ensure
    @ip = previous_ip if previous_ip
    token_ids.concat(UserAuthToken.where(user_id:).pluck(:id) - before) if before
  end
end
QsqlTopicListBench::RackClient.prepend(wrapper)

begin
  load File.expand_path("../phase3/run.rb", __dir__)
ensure
  deleted = UserAuthToken.where(id: token_ids).delete_all
  remaining = UserAuthToken.where(id: token_ids).count
  puts "Documented scratch parity: removed #{deleted} created auth tokens; remaining=#{remaining}"
  raise "scratch login cleanup failed" unless remaining.zero?
end
