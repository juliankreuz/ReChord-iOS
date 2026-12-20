// ReChordCore — Multi-account & Brand channel session models (Android AccountSessions.kt parity).
// Stored exclusively in Keychain (never UserDefaults).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation

/// One Personal or Brand channel identity available under a Google login.
public struct YouTubeProfile: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { profileId }
    public let profileId: String
    public var name: String
    public var handle: String
    public var avatarURL: URL?
    public var pageId: String?
    public var dataSyncId: String?
    public var authUser: String?
    public var isBrandAccount: Bool

    public init(
        profileId: String,
        name: String,
        handle: String = "",
        avatarURL: URL? = nil,
        pageId: String? = nil,
        dataSyncId: String? = nil,
        authUser: String? = nil,
        isBrandAccount: Bool = false
    ) {
        self.profileId = profileId
        self.name = name
        self.handle = handle
        self.avatarURL = avatarURL
        self.pageId = pageId
        self.dataSyncId = dataSyncId
        self.authUser = authUser
        self.isBrandAccount = isBrandAccount
    }

    public static func makeProfileId(pageId: String?, dataSyncId: String?, name: String) -> String {
        if let p = pageId?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            return p
        }
        if let d = dataSyncId?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
            return d
        }
        return "profile:\(AccountSessionsHelper.sha256Hex(name).prefix(16))"
    }
}

/// A saved Google login kept independently from every other captured login.
public struct GoogleAccountSession: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { accountId }
    public let accountId: String
    public var cookie: String
    public var name: String
    public var email: String
    public var profiles: [YouTubeProfile]
    public var activeProfileId: String?
    public var visitorData: String?
    public var clientVersion: String?

    public init(
        accountId: String,
        cookie: String,
        name: String = "",
        email: String = "",
        profiles: [YouTubeProfile] = [],
        activeProfileId: String? = nil,
        visitorData: String? = nil,
        clientVersion: String? = nil
    ) {
        self.accountId = accountId
        self.cookie = cookie
        self.name = name
        self.email = email
        self.profiles = profiles
        self.activeProfileId = activeProfileId
        self.visitorData = visitorData
        self.clientVersion = clientVersion
    }

    public var resolvedActiveProfile: YouTubeProfile? {
        if let activeProfileId, let match = profiles.first(where: { $0.profileId == activeProfileId }) {
            return match
        }
        return profiles.first
    }

    public static func makeAccountId(cookie: String, dataSyncId: String?) -> String {
        if let d = dataSyncId?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
            return d
        }
        return String(AccountSessionsHelper.sha256Hex(cookie).prefix(24))
    }
}

/// Persisted snapshot of all saved Google sessions and the currently active account/profile.
public struct SavedAccountSessionsSnapshot: Codable, Sendable, Equatable {
    public var accounts: [GoogleAccountSession]
    public var activeAccountId: String?
    public var activeProfileId: String?

    public init(
        accounts: [GoogleAccountSession] = [],
        activeAccountId: String? = nil,
        activeProfileId: String? = nil
    ) {
        self.accounts = accounts
        self.activeAccountId = activeAccountId
        self.activeProfileId = activeProfileId
    }
}

/// Pure ordering and lookup helpers mirroring Android `AccountSessions.kt`.
public enum AccountSessionsHelper {
    public struct ProfilePointer: Equatable, Hashable, Sendable {
        public let accountId: String
        public let profileId: String

        public init(accountId: String, profileId: String) {
            self.accountId = accountId
            self.profileId = profileId
        }
    }

    /// Stable selector/swipe order: account insertion order, then profile order.
    public static func flattenedProfiles(_ accounts: [GoogleAccountSession]) -> [ProfilePointer] {
        accounts.flatMap { account in
            account.profiles.map { ProfilePointer(accountId: account.accountId, profileId: $0.profileId) }
        }
    }

    /// Returns the next (forward = true) or previous (forward = false) profile across all accounts,
    /// or `nil` when at the boundary (matching Android `adjacentProfile`).
    public static func adjacentProfile(
        in accounts: [GoogleAccountSession],
        accountId: String?,
        profileId: String?,
        forward: Bool
    ) -> ProfilePointer? {
        guard let accountId, let profileId else { return nil }
        let items = flattenedProfiles(accounts)
        guard let index = items.firstIndex(of: ProfilePointer(accountId: accountId, profileId: profileId)) else {
            return nil
        }
        let nextIndex = index + (forward ? 1 : -1)
        guard items.indices.contains(nextIndex) else { return nil }
        return items[nextIndex]
    }

    public static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
