# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "rack/mock"
require "time"
require "uri"

module QsqlTopicListVerify
  ARMS = { original_ar: nil, rewritten_ar: "rewritten_ar", qsql_unprepared: "unprepared", qsql_prepared: "prepared" }.freeze
  PAGES = { p1: "/latest.json", p2: "/latest.json?page=1" }.freeze
  USERS = %w[qsql_viewer qsql_steward qsql_newcomer].freeze

  # Independent Rack capture: never loads the author's bench.rb or measure.rb.
  class Session
    TOKEN = "_t"

    attr_reader :rotations

    def initialize(username)
      @app = Rails.application
      @origin = "http://#{GlobalSetting.hostname}"
      @username = username
      @cookie = {}
      @rotations = 0
    end

    def login!
      status, _, bytes = request("/session/csrf.json", capture: true)
      raise "CSRF request failed: #{status}" unless status == 200
      form = URI.encode_www_form(login: @username, password: ENV.fetch("QSQL_PASSWORD", "QsqlPhaseOne!Bench927"))
      status, _, bytes = request("/session.json", capture: true, form:, csrf: JSON.parse(bytes).fetch("csrf"))
      raise "Login failed for #{@username}: #{status}" unless status == 200 && @cookie.key?(TOKEN) && !JSON.parse(bytes)["error"]
    end

    def request(path, arm = :original_ar, capture: false, form: nil, csrf: nil)
      env = Rack::MockRequest.env_for(@origin + path, method: form ? "POST" : "GET", input: form || "",
        "HTTP_HOST" => GlobalSetting.hostname, "HTTP_ACCEPT" => "application/json", "HTTP_ACCEPT_LANGUAGE" => "en",
        "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest", "HTTP_USER_AGENT" => "Mozilla/5.0 (X11; Linux x86_64) QsqlTopicListVerify/1.0",
        "REMOTE_ADDR" => "127.0.0.1")
      env["HTTP_COOKIE"] = @cookie.map { |name, value| "#{name}=#{value}" }.join("; ") unless @cookie.empty?
      env["HTTP_X_QSQL_BENCH"] = ARMS.fetch(arm) if ARMS.fetch(arm)
      if form
        env["CONTENT_TYPE"] = "application/x-www-form-urlencoded"
        env["HTTP_ORIGIN"] = @origin
        env["HTTP_REFERER"] = @origin + "/login"
        env["HTTP_X_CSRF_TOKEN"] = csrf
      end
      status, headers, body = @app.call(env)
      bytes = +"".b if capture
      begin
        body.each { |chunk| bytes << chunk if capture }
      ensure
        body.close if body.respond_to?(:close)
      end
      if (cookies = headers["Set-Cookie"] || headers["set-cookie"])
        Array(cookies).each do |value|
          value.each_line do |line|
            name, val = line.split(";", 2).first.strip.split("=", 2)
            next unless val
            @rotations += 1 if name == TOKEN && @cookie.key?(TOKEN) && val != @cookie[TOKEN]
            val.empty? ? @cookie.delete(name) : @cookie[name] = val
          end
        end
      end
      [status, headers, bytes]
    end

    def assert_latest(response)
      status, headers = response
      username = headers["X-Discourse-Username"] || headers["x-discourse-username"]
      content_type = headers["Content-Type"] || headers["content-type"]
      raise "Expected authenticated JSON for #{@username} (got HTTP #{status}, username #{username.inspect})" unless
        status == 200 && username == @username && content_type&.start_with?("application/json")
    end
  end

  def self.parity!(dir, clients, stage)
    results = []
    clients.each do |username, client|
      ids = {}
      PAGES.each do |page, path|
        ar = nil
        ARMS.each_key do |arm|
          response = client.request(path, arm, capture: true)
          client.assert_latest(response)
          bytes = response.last
          base = "#{stage}-#{username}-#{page}"
          filename = "#{dir}/#{base}-#{arm}.json"
          File.binwrite(filename, bytes)
          topics = JSON.parse(bytes).fetch("topic_list").fetch("topics")
          restricted = topics.count { |t| t.fetch("category_id") == 11 }
          raise "Unexpected permissions (#{username}/#{page}: #{restricted})" unless restricted == (username == USERS.last ? 0 : {p1: 2, p2: 3}.fetch(page))
          page_ids = topics.map { |t| t.fetch("id") }
          raise "Unexpected page size/duplicates" unless page_ids.size == 30 && page_ids.uniq.size == 30
          ids[page] ||= page_ids
          ar ||= bytes if arm == :original_ar
          equal = ar == bytes
          results << { user: username, page:, arm:, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), restricted_topics: restricted, identical_to_ar: equal }
          next if equal
          system("diff", "-a", "-u", "#{dir}/#{base}-original_ar.json", path, out: "#{dir}/#{base}-#{arm}.diff")
        end
      end
      raise "Overlapping pages for #{username}" unless (ids.fetch(:p1) & ids.fetch(:p2)).empty?
    end
    File.write("#{dir}/parity-#{stage}.json", JSON.pretty_generate(results) + "\n")
    raise "Byte parity failed (#{stage}); see parity files" unless results.all? { |r| r.fetch(:identical_to_ar) }
    puts "parity #{stage}: #{results.size} captures, #{results.count { |r| r[:arm] != :original_ar }} comparisons identical"
  end
end
