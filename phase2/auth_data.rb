# frozen_string_literal: true

module Phase2
  module AuthData
    extend Qsql::Queries

    Token = one <<~SQL
      SELECT * FROM user_auth_tokens
      WHERE rotated_at > :cutoff AND (auth_token = :token OR prev_auth_token = :token)
      ORDER BY id LIMIT 1
    SQL
    ActingUser = one <<~SQL
      SELECT * FROM users WHERE id = :id
    SQL
    UserOptions = one <<~SQL
      SELECT * FROM user_options WHERE user_id = :user_id LIMIT 1
    SQL
    MarkUnseen = exec <<~SQL
      UPDATE user_auth_tokens SET auth_token_seen = FALSE
      WHERE id = :id AND prev_auth_token = :token AND rotated_at < :cutoff
    SQL
    MarkSeen = exec <<~SQL
      UPDATE user_auth_tokens SET auth_token_seen = TRUE, seen_at = :at
      WHERE id = :id AND auth_token = :token
    SQL
    Rotate = one <<~SQL
      UPDATE user_auth_tokens SET auth_token_seen = FALSE, seen_at = NULL,
        user_agent = :user_agent, client_ip = :client_ip,
        prev_auth_token = CASE WHEN auth_token_seen THEN auth_token ELSE prev_auth_token END,
        auth_token = :new_token, rotated_at = :now
      WHERE id = :id AND (auth_token_seen OR rotated_at < :safeguard)
      RETURNING *
    SQL
    TokenLog = exec <<~SQL
      INSERT INTO user_auth_token_logs (action, user_auth_token_id, user_id, auth_token, user_agent, client_ip, path, created_at)
      VALUES (:action, :token_id, :user_id, :token, :user_agent, :client_ip, :path, :at)
    SQL

    # Keep the default cookie provider, decryption, limiter, suspension gates,
    # session refresh/cookie writing and Redis behavior. Only replace its reads/writes.
    module TokenClass
      def lookup(unhashed_token, opts = nil)
        return Phase2.measure(:data) { super } unless Phase2.active?
        Phase2.measure(:data) do
          hash = hash_token(unhashed_token)
          now = Time.zone.now
          row = Phase2.record(Token, self, token: hash, cutoff: SiteSetting.maximum_session_age.hours.ago(now))
          if !row
            Phase2::AuthData.log("miss token", nil, hash, opts) if SiteSetting.verbose_auth_token_logging
            next nil
          end

          if row.auth_token != hash && row.prev_auth_token == hash && row.auth_token_seen
            count = MarkUnseen.call(Phase2.db, id: row.id, token: hash, cutoff: 1.minute.ago(now))
            if SiteSetting.verbose_auth_token_logging
              Phase2::AuthData.log(count.zero? ? "prev seen token unchanged" : "prev seen token", row, hash, opts)
            end
          end
          if opts && opts[:seen] && !row.auth_token_seen && row.auth_token == hash
            changed = MarkSeen.call(Phase2.db, id: row.id, token: hash, at: now) == 1
            if changed
              row.auth_token_seen = true
              row.seen_at = now
            end
            if SiteSetting.verbose_auth_token_logging
              Phase2::AuthData.log(changed ? "seen token" : "seen wrong token", row, hash, opts)
            end
          end
          row
        end
      end
    end

    module TokenInstance
      def acting_user
        return Phase2.measure(:data) { super } unless Phase2.active?
        return association(:user).target if association(:user).loaded?
        Phase2.set(self, :user, Phase2.record(ActingUser, User, id: user_id))
      end

      def impersonated_user
        return super unless Phase2.active?
        return if impersonated_user_id.blank? || impersonation_expires_at.blank? || impersonation_expires_at.past?
        guardian = Guardian.new(acting_user)
        puppet = Phase2.record(ActingUser, User, id: impersonated_user_id)
        return unless guardian.can_impersonate?(puppet)
        puppet.tap { |user| user.is_impersonating = true }
      end

      def rotate!(info = nil)
        return super unless Phase2.active?
        Phase2.measure(:data) do
          now = Time.zone.now
          token = SecureRandom.hex(16)
          hash = UserAuthToken.hash_token(token)
          agent = info&.[](:user_agent) || user_agent
          ip = info&.[](:client_ip) || client_ip
          row = Rotate.call(Phase2.db, id: id, user_agent: agent, client_ip: ip&.to_s,
                            new_token: hash, now: now, safeguard: 30.seconds.ago(now))
          next false if row.nil?
          row.to_h.each { |name, value| public_send("#{name}=", value) }
          self.unhashed_auth_token = token
          Phase2::AuthData.log("rotate", self, auth_token, info, user_agent: user_agent, client_ip: client_ip)
          true
        end
      end
    end

    module UserRecord
      def user_option
        return Phase2.measure(:data) { super } unless Phase2.active?
        return association(:user_option).target if association(:user_option).loaded?
        options = Phase2.record(UserOptions, UserOption, user_id: id)
        Phase2.set(options, :user, self) if options
        Phase2.set(self, :user_option, options)
      end
    end

    def self.log(action, record, hash, opts, user_agent: opts&.[](:user_agent), client_ip: opts&.[](:client_ip))
      TokenLog.call(Phase2.db, action: action, token_id: record&.id, user_id: record&.user_id,
                    token: hash, user_agent: user_agent, client_ip: client_ip&.to_s,
                    path: opts&.[](:path), at: Time.zone.now)
    end

    def self.install!
      UserAuthToken.singleton_class.prepend(TokenClass)
      UserAuthToken.prepend(TokenInstance)
      User.prepend(UserRecord)
    end
  end
end
