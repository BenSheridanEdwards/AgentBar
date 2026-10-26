import Foundation

enum ClaudeOAuthUsageRateLimitGate {
    private static let legacyBlockedUntilKey = "claudeOAuthUsageRateLimitBlockedUntilV1"
    private static let blockedUntilKeyPrefix = "claudeOAuthUsageRateLimitBlockedUntilV2."
    static let defaultCooldown: TimeInterval = 60 * 5
    private static let lock = NSLock()

    static func blockedUntil(
        accessToken: String,
        interaction _: ProviderInteraction = ProviderInteractionContext.current,
        now: Date = Date()) -> Date?
    {
        self.currentBlockedUntil(accessToken: accessToken, now: now)
    }

    static func currentBlockedUntil(accessToken: String, now: Date = Date()) -> Date? {
        self.lock.withLock {
            let defaults = self.purgedDefaults(now: now)
            let key = self.blockedUntilKey(accessToken: accessToken)
            guard let raw = defaults.object(forKey: key) as? Double else {
                return nil
            }
            return Date(timeIntervalSince1970: raw)
        }
    }

    static func recordRateLimit(accessToken: String, retryAfter: Date?, now: Date = Date()) {
        self.lock.withLock {
            let defaults = self.purgedDefaults(now: now)
            let key = self.blockedUntilKey(accessToken: accessToken)
            let candidate = ClaudeUsageBackoffStore.validatedDeadline(retryAfter, now: now)
                ?? now.addingTimeInterval(self.defaultCooldown)
            let existing = (defaults.object(forKey: key) as? Double)
                .map(Date.init(timeIntervalSince1970:))
            let blockedUntil = max(existing ?? candidate, candidate)
            defaults.set(blockedUntil.timeIntervalSince1970, forKey: key)
        }
    }

    static func recordSuccess(accessToken: String, now: Date = Date()) {
        self.lock.withLock {
            let defaults = self.purgedDefaults(now: now)
            defaults.removeObject(forKey: self.blockedUntilKey(accessToken: accessToken))
        }
    }

    private static func blockedUntilKey(accessToken: String) -> String {
        self.blockedUntilKeyPrefix + ClaudeOAuthCredentialsStore.sha256Hex(Data(accessToken.utf8))
    }

    private static func purgedDefaults(now: Date) -> UserDefaults {
        let defaults = ClaudeOAuthKeychainPromptPreference.userDefaults(or: .standard)
        defaults.removeObject(forKey: self.legacyBlockedUntilKey)
        for (key, value) in defaults.dictionaryRepresentation()
            where key.hasPrefix(self.blockedUntilKeyPrefix)
        {
            guard let timestamp = value as? Double,
                  ClaudeUsageBackoffStore.validatedDeadline(Date(timeIntervalSince1970: timestamp), now: now) != nil
            else {
                defaults.removeObject(forKey: key)
                continue
            }
        }
        return defaults
    }

    #if DEBUG
    static func storageKeyForTesting(accessToken: String) -> String {
        self.blockedUntilKey(accessToken: accessToken)
    }

    static func resetForTesting() {
        self.lock.withLock {
            let defaults = ClaudeOAuthKeychainPromptPreference.userDefaults(or: .standard)
            defaults.removeObject(forKey: self.legacyBlockedUntilKey)
            for key in defaults.dictionaryRepresentation().keys
                where key.hasPrefix(self.blockedUntilKeyPrefix)
            {
                defaults.removeObject(forKey: key)
            }
        }
    }
    #endif
}
