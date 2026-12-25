// ReChordNetwork — Unified Online Music Coordinator across YouTube Music, JioSaavn, Open Add-ons & Downloads.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore

/// Summary report returned by bulk add-on import (Android `BulkSourceImportDialog` parity).
public struct BulkAddonImportResult: Sendable, Equatable {
    public let added: Int
    public let skippedDuplicates: Int
    public let failures: [String]

    public init(added: Int, skippedDuplicates: Int, failures: [String]) {
        self.added = added
        self.skippedDuplicates = skippedDuplicates
        self.failures = failures
    }

    public var summaryLine: String {
        "Added \(added) · Skipped \(skippedDuplicates) duplicates · \(failures.count) failed"
    }
}

/// How a newly captured YouTube Music login updates saved multi-account sessions.
public enum YouTubeSignInMode: Sendable, Equatable {
    /// Update or replace the active account entry (standard Settings sign-in).
    case replaceActive
    /// Append as an additional Google account without erasing existing saved accounts.
    case addAccount
}

/// Unified source manager powering Home, Explore, Search, Add-ons, and Playback stream resolution.
@MainActor
@Observable
public final class OnlineMusicStore {
    public static let maxBulkImportURLs = 50

    public private(set) var homeShelves: [BrowseShelf] = []
    public private(set) var recentsShelf: BrowseShelf?
    public private(set) var exploreShelves: [BrowseShelf] = []
    public private(set) var moodGenreSections: [MoodGenreSection] = []
    public private(set) var topPicks: [TopPick] = []
    public private(set) var homeContinuationToken: String?
    public private(set) var isLoadingHome: Bool = false
    public private(set) var isLoadingMoreHome: Bool = false
    public private(set) var isLoadingExplore: Bool = false
    public private(set) var isSignedInToYouTube: Bool = false
    public private(set) var currentAccount: YouTubeAccountInfo?
    public private(set) var googleAccounts: [GoogleAccountSession] = []
    public private(set) var activeAccountId: String?
    public private(set) var activeProfileId: String?
    public private(set) var isLoadingChannels: Bool = false
    public private(set) var authRevision: Int = 0
    public private(set) var lastHomeError: String?
    public private(set) var sessionExpiredNotice: String?
    public private(set) var libraryShelves: [BrowseShelf] = []
    public private(set) var youtubeLikedSongs: [Song] = []
    public private(set) var youtubeLikedSongIds: Set<String> = []
    public private(set) var librarySongs: [Song] = []
    public private(set) var likedContinuationToken: String?
    public private(set) var isLoadingMoreLikedSongs: Bool = false
    public private(set) var isLoadingLibrary: Bool = false
    public private(set) var libraryError: String?
    public private(set) var playlistMembership = PlaylistMembershipIndex()
    /// Mirrored from `AppSettings.appMode == .localOnly` as defense-in-depth against online streaming.
    public var isLocalOnlyMode: Bool = false
    /// Mirrored from `AppSettings.hideExplicitContent` to filter explicit tracks across feeds, search, browse, and radio.
    public var hideExplicitContent: Bool = false
    /// Mirrored from `AppSettings.qobuzEnabled` to gate Qobuz direct-source lossless playback.
    public var qobuzEnabled: Bool = true
    /// Shared Qobuz account & stream store.
    public let qobuz: QobuzStore = .shared

    /// Active profile avatar URL for the top-right account button (prefers live `account_menu`, falls back to cached saved profile).
    public var activeAvatarURL: URL? {
        if let live = currentAccount?.avatarURL {
            return live
        }
        guard let activeAccount = googleAccounts.first(where: { $0.accountId == activeAccountId }) else {
            return nil
        }
        if let activeProfileId,
           let profile = activeAccount.profiles.first(where: { $0.profileId == activeProfileId }),
           let url = profile.avatarURL {
            return url
        }
        return activeAccount.resolvedActiveProfile?.avatarURL
    }

    /// Best human-readable display name for the active YouTube Music profile.
    public var activeAccountDisplayName: String? {
        if let name = currentAccount?.name, !name.isEmpty {
            return name
        }
        if let activeAccount = googleAccounts.first(where: { $0.accountId == activeAccountId }) {
            if let profileName = activeAccount.resolvedActiveProfile?.name, !profileName.isEmpty {
                return profileName
            }
            if !activeAccount.name.isEmpty { return activeAccount.name }
            if !activeAccount.email.isEmpty { return activeAccount.email }
        }
        return nil
    }

    public var addons: [AddonConfig] {
        didSet { persistAddons() }
    }

    public let innerTube: InnerTubeClient
    public let streamResolver: StreamResolver
    public let jioSaavn: JioSaavnClient
    public let downloads: DownloadStore
    public let importedPlaylists: ImportedPlaylistStore

    private let defaults: UserDefaults
    private let keychain: KeychainStore
    private var addonClients: [String: AddonClient] = [:]
    private var homeLoadGeneration: Int = 0
    private var exploreLoadGeneration: Int = 0
    private var libraryLoadGeneration: Int = 0
    private var accountLoadGeneration: Int = 0
    private var profileSwitchTask: Task<Void, Never>?
    private var moodCategoryCache: [String: [BrowseShelf]] = [:]
    private var artistDiscographyCache: [String: [Song]] = [:]
    private static let maxArtistDiscographyCache = 16
    private var hasHydratedSavedSessions: Bool = false
    private var savedSessionsHydrationTask: Task<Void, Never>?
    private var hasModifiedSavedSessionsBeforeHydration: Bool = false
    private static let addonsKey = "rechord.network.addons"
    private static let savedSessionsKeychainAccount = "rechord.ytm.savedSessions.v1"

    public init(
        innerTube: InnerTubeClient = .shared,
        streamResolver: StreamResolver = .shared,
        jioSaavn: JioSaavnClient = .shared,
        downloads: DownloadStore = DownloadStore(),
        importedPlaylists: ImportedPlaylistStore = ImportedPlaylistStore(),
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore(),
        deferStartupIO: Bool = false
    ) {
        self.innerTube = innerTube
        self.streamResolver = streamResolver
        self.jioSaavn = jioSaavn
        self.downloads = downloads
        self.importedPlaylists = importedPlaylists
        self.defaults = defaults
        self.keychain = keychain

        if let data = defaults.data(forKey: Self.addonsKey),
           let decoded = try? JSONDecoder().decode([AddonConfig].self, from: data) {
            self.addons = decoded
        } else {
            self.addons = []
        }

        if !deferStartupIO {
            loadSavedSessionsFromKeychain()
            hasHydratedSavedSessions = true

            Task {
                await refreshAuthState()
            }
        }
    }

    /// Hydrates saved Keychain sessions, downloads index, and imported playlists off `@MainActor`,
    /// then refreshes YouTube Music authentication state once saved sessions are loaded.
    public func hydrateStartupStateIfNeeded() async {
        async let sessionsBoot: Void = hydrateSavedSessionsIfNeeded()
        async let downloadsBoot: Void = downloads.hydrateFromDiskIfNeeded()
        async let playlistsBoot: Void = importedPlaylists.hydrateFromDiskIfNeeded()
        _ = await (sessionsBoot, downloadsBoot, playlistsBoot)
        await refreshAuthState()
    }

    public func refreshAuthState() async {
        await hydrateSavedSessionsIfNeeded()
        let signedIn = await innerTube.isSignedIn
        isSignedInToYouTube = signedIn
        guard signedIn else {
            currentAccount = nil
            return
        }
        // Migrate an existing single-account Keychain session into saved multi-account sessions seamlessly.
        if googleAccounts.isEmpty, let creds = await innerTube.currentSessionCredentials() {
            upsertSavedAccount(from: creds, mode: .replaceActive)
        }
        if currentAccount == nil {
            await loadAccount()
        }
        if libraryShelves.isEmpty && youtubeLikedSongs.isEmpty {
            await loadLibrary(force: false)
        }
    }

    /// Hydrates live account name, email/handle, and circular avatar URL from `youtubei/v1/account/account_menu`.
    public func loadAccount() async {
        guard await innerTube.isSignedIn else {
            currentAccount = nil
            return
        }
        let gen = accountLoadGeneration
        guard let info = try? await innerTube.accountMenu() else {
            return
        }
        guard gen == accountLoadGeneration else { return }
        currentAccount = info

        // Merge hydrated display name, email, and avatar back into the active saved session.
        if let idx = activeAccountIndex() {
            var account = googleAccounts[idx]
            if !info.name.isEmpty {
                account.name = info.name
            }
            if !info.email.isEmpty && info.email.contains("@") {
                account.email = info.email
            } else if account.email.isEmpty && !info.email.isEmpty {
                account.email = info.email
            }
            if let pIdx = activeProfileIndex(in: account) {
                var profile = account.profiles[pIdx]
                if !info.name.isEmpty { profile.name = info.name }
                if profile.handle.isEmpty && !info.email.isEmpty {
                    profile.handle = info.email
                }
                if let avatar = info.avatarURL { profile.avatarURL = avatar }
                account.profiles[pIdx] = profile
            } else if account.profiles.isEmpty {
                let creds = await innerTube.currentSessionCredentials()
                let profileId = YouTubeProfile.makeProfileId(
                    pageId: creds?.pageId,
                    dataSyncId: creds?.dataSyncId,
                    name: info.name
                )
                let profile = YouTubeProfile(
                    profileId: profileId,
                    name: info.name,
                    handle: info.email,
                    avatarURL: info.avatarURL,
                    pageId: creds?.pageId,
                    dataSyncId: creds?.dataSyncId,
                    authUser: creds?.authUser ?? "0",
                    isBrandAccount: creds?.pageId != nil
                )
                account.profiles = [profile]
                account.activeProfileId = profile.profileId
                activeProfileId = profile.profileId
            }
            googleAccounts[idx] = account
            persistSavedSessions()
        }
    }

    /// Discovers Personal + Brand YouTube channels under the active Google account via
    /// `youtubei/v1/account/accounts_list`, falling back to `www.youtube.com/getAccountSwitcherEndpoint`.
    public func loadChannels(force: Bool = false) async {
        guard await innerTube.isSignedIn else { return }
        if !force && isLoadingChannels { return }
        let gen = accountLoadGeneration
        isLoadingChannels = true
        defer {
            if gen == accountLoadGeneration {
                isLoadingChannels = false
            }
        }

        if googleAccounts.isEmpty, let creds = await innerTube.currentSessionCredentials() {
            upsertSavedAccount(from: creds, mode: .replaceActive)
        }
        if currentAccount == nil {
            await loadAccount()
        }
        guard gen == accountLoadGeneration else { return }

        var channels = (try? await innerTube.accountsList()) ?? []
        if channels.isEmpty {
            channels = (try? await innerTube.accountSwitcher()) ?? []
        }
        guard gen == accountLoadGeneration, !channels.isEmpty else { return }

        if let targetAccountId = activeAccountId ?? googleAccounts.first?.accountId {
            let creds = await innerTube.currentSessionCredentials()
            guard gen == accountLoadGeneration,
                  let idx = googleAccounts.firstIndex(where: { $0.accountId == targetAccountId }) else {
                return
            }
            var account = googleAccounts[idx]
            let authUser = creds?.authUser ?? account.resolvedActiveProfile?.authUser ?? "0"

            let discoveredProfiles: [YouTubeProfile] = channels.map { channel in
                let profileId = YouTubeProfile.makeProfileId(
                    pageId: channel.pageId,
                    dataSyncId: channel.dataSyncId,
                    name: channel.name
                )
                return YouTubeProfile(
                    profileId: profileId,
                    name: channel.name,
                    handle: channel.subtitle,
                    avatarURL: channel.avatarURL,
                    pageId: channel.pageId,
                    dataSyncId: channel.dataSyncId,
                    authUser: authUser,
                    isBrandAccount: channel.pageId != nil
                )
            }

            account.profiles = discoveredProfiles

            // Preserve match against the active credentials' pageId / dataSyncId, or web-selected channel.
            let matchedProfile: YouTubeProfile? =
                discoveredProfiles.first(where: { p in
                    if let activePage = creds?.pageId, !activePage.isEmpty, p.pageId == activePage {
                        return true
                    }
                    if let activeSync = creds?.dataSyncId, !activeSync.isEmpty, p.dataSyncId == activeSync {
                        return true
                    }
                    return false
                })
                ?? channels.first(where: \.activeOnWeb).flatMap { webChannel in
                    discoveredProfiles.first(where: {
                        $0.profileId == YouTubeProfile.makeProfileId(
                            pageId: webChannel.pageId,
                            dataSyncId: webChannel.dataSyncId,
                            name: webChannel.name
                        )
                    })
                }
                ?? discoveredProfiles.first

            if let matchedProfile {
                account.activeProfileId = matchedProfile.profileId
                activeProfileId = matchedProfile.profileId
                if currentAccount == nil {
                    currentAccount = YouTubeAccountInfo(
                        name: matchedProfile.name,
                        email: matchedProfile.handle.isEmpty ? account.email : matchedProfile.handle,
                        avatarURL: matchedProfile.avatarURL
                    )
                }
            }
            if account.name.isEmpty, let first = discoveredProfiles.first {
                account.name = first.name
            }
            googleAccounts[idx] = account
            persistSavedSessions()
        }
    }

    /// Switches to a specific saved Google account + YouTube channel (Personal or Brand) and reloads all feeds.
    public func selectProfile(accountId: String, profileId: String) async {
        await hydrateSavedSessionsIfNeeded()
        guard let accountIndex = googleAccounts.firstIndex(where: { $0.accountId == accountId }),
              let profile = googleAccounts[accountIndex].profiles.first(where: { $0.profileId == profileId }) else {
            return
        }
        if accountId == activeAccountId && profileId == activeProfileId {
            return
        }

        accountLoadGeneration += 1
        let gen = accountLoadGeneration
        var account = googleAccounts[accountIndex]
        account.activeProfileId = profile.profileId
        googleAccounts[accountIndex] = account
        activeAccountId = account.accountId
        activeProfileId = profile.profileId
        persistSavedSessions()

        let credentials = YouTubeSessionCredentials(
            cookie: account.cookie,
            dataSyncId: profile.dataSyncId,
            pageId: profile.pageId,
            authUser: profile.authUser ?? "0",
            visitorData: account.visitorData,
            clientVersion: account.clientVersion ?? PlayerClientProfile.webRemix.clientVersion,
            loggedIn: true
        )
        await streamResolver.invalidateAll()
        await innerTube.setSession(credentials)
        let signedIn = await innerTube.isSignedIn
        guard gen == accountLoadGeneration else { return }
        isSignedInToYouTube = signedIn
        currentAccount = YouTubeAccountInfo(
            name: profile.name,
            email: profile.handle.isEmpty ? account.email : profile.handle,
            avatarURL: profile.avatarURL
        )
        resetFeedCachesForAuthChange()
        await refreshAllFeedsAfterAuthChange()
    }

    /// Steps to the next (`forward == true`) or previous (`forward == false`) profile across saved accounts.
    /// Returns `false` when already at the boundary so the avatar button can play a spring bounce.
    @discardableResult
    public func stepProfile(forward: Bool) -> Bool {
        guard let next = AccountSessionsHelper.adjacentProfile(
            in: googleAccounts,
            accountId: activeAccountId,
            profileId: activeProfileId,
            forward: forward
        ) else {
            return false
        }
        profileSwitchTask?.cancel()
        profileSwitchTask = Task { [weak self] in
            await self?.selectProfile(accountId: next.accountId, profileId: next.profileId)
        }
        return true
    }

    /// Signs out and removes one saved Google account. If it was active, switches to the first remaining account
    /// (or signs out completely if no saved accounts remain).
    public func removeAccount(accountId: String) async {
        await hydrateSavedSessionsIfNeeded()
        let wasActive = (accountId == activeAccountId)
        googleAccounts.removeAll { $0.accountId == accountId }

        if !wasActive {
            persistSavedSessions()
            return
        }

        accountLoadGeneration += 1
        let gen = accountLoadGeneration
        await streamResolver.invalidateAll()
        if let fallback = googleAccounts.first {
            let fallbackProfile = fallback.resolvedActiveProfile
            activeAccountId = fallback.accountId
            activeProfileId = fallbackProfile?.profileId
            persistSavedSessions()
            let credentials = YouTubeSessionCredentials(
                cookie: fallback.cookie,
                dataSyncId: fallbackProfile?.dataSyncId,
                pageId: fallbackProfile?.pageId,
                authUser: fallbackProfile?.authUser ?? "0",
                visitorData: fallback.visitorData,
                clientVersion: fallback.clientVersion ?? PlayerClientProfile.webRemix.clientVersion,
                loggedIn: true
            )
            await innerTube.setSession(credentials)
            let signedIn = await innerTube.isSignedIn
            guard gen == accountLoadGeneration else { return }
            isSignedInToYouTube = signedIn
            if let fallbackProfile {
                currentAccount = YouTubeAccountInfo(
                    name: fallbackProfile.name,
                    email: fallbackProfile.handle.isEmpty ? fallback.email : fallbackProfile.handle,
                    avatarURL: fallbackProfile.avatarURL
                )
            } else {
                currentAccount = nil
            }
            resetFeedCachesForAuthChange()
            await refreshAllFeedsAfterAuthChange()
        } else {
            activeAccountId = nil
            activeProfileId = nil
            currentAccount = nil
            persistSavedSessions()
            await innerTube.setSession(nil)
            guard gen == accountLoadGeneration else { return }
            isSignedInToYouTube = false
            resetFeedCachesForAuthChange()
            await refreshAllFeedsAfterAuthChange()
        }
    }

    /// Immediately persists the YouTube Music session, invalidates any in-flight guest feed load,
    /// and clears stale guest shelves so the Home screen transitions cleanly into loading.
    public func applyYouTubeSession(
        _ credentials: YouTubeSessionCredentials?,
        mode: YouTubeSignInMode = .replaceActive
    ) async {
        await hydrateSavedSessionsIfNeeded()
        accountLoadGeneration += 1
        let gen = accountLoadGeneration
        await streamResolver.invalidateAll()
        if let credentials {
            upsertSavedAccount(from: credentials, mode: mode)
            await innerTube.setSession(credentials)
            let signedIn = await innerTube.isSignedIn
            guard gen == accountLoadGeneration else { return }
            isSignedInToYouTube = signedIn
            currentAccount = nil
        } else {
            if let activeAccountId {
                googleAccounts.removeAll { $0.accountId == activeAccountId }
            } else {
                googleAccounts.removeAll()
            }
            if let fallback = googleAccounts.first {
                let fallbackProfile = fallback.resolvedActiveProfile
                activeAccountId = fallback.accountId
                activeProfileId = fallbackProfile?.profileId
                persistSavedSessions()
                let fallbackCreds = YouTubeSessionCredentials(
                    cookie: fallback.cookie,
                    dataSyncId: fallbackProfile?.dataSyncId,
                    pageId: fallbackProfile?.pageId,
                    authUser: fallbackProfile?.authUser ?? "0",
                    visitorData: fallback.visitorData,
                    clientVersion: fallback.clientVersion ?? PlayerClientProfile.webRemix.clientVersion,
                    loggedIn: true
                )
                await innerTube.setSession(fallbackCreds)
                let signedIn = await innerTube.isSignedIn
                guard gen == accountLoadGeneration else { return }
                isSignedInToYouTube = signedIn
                currentAccount = nil
            } else {
                activeAccountId = nil
                activeProfileId = nil
                currentAccount = nil
                persistSavedSessions()
                await innerTube.setSession(nil)
                guard gen == accountLoadGeneration else { return }
                isSignedInToYouTube = false
            }
        }
        resetFeedCachesForAuthChange()
    }

    private func resetFeedCachesForAuthChange() {
        homeLoadGeneration += 1
        exploreLoadGeneration += 1
        libraryLoadGeneration += 1
        authRevision += 1

        homeShelves = []
        recentsShelf = nil
        exploreShelves = []
        moodGenreSections = []
        topPicks = []
        libraryShelves = []
        youtubeLikedSongs = []
        youtubeLikedSongIds = []
        librarySongs = []
        likedContinuationToken = nil
        isLoadingMoreLikedSongs = false
        homeContinuationToken = nil
        lastHomeError = nil
        libraryError = nil
        sessionExpiredNotice = nil
        moodCategoryCache.removeAll()
        playlistMembership = PlaylistMembershipIndex()
        isLoadingHome = false
        isLoadingMoreHome = false
        isLoadingLibrary = false
    }

    /// Forces a fresh reload of Account info, Home (with Recents + Top Picks), and Explore (with Moods & Genres).
    public func refreshAllFeedsAfterAuthChange() async {
        async let accountTask: Void = loadAccount()
        async let homeTask: Void = refreshHome(force: true)
        async let exploreTask: Void = refreshExplore(force: true)
        async let libraryTask: Void = loadLibrary(force: true)
        _ = await (accountTask, homeTask, exploreTask, libraryTask)
    }

    /// Saves (or clears) the YouTube Music session and awaits a fresh Home + Explore reload.
    public func saveYouTubeSession(
        _ credentials: YouTubeSessionCredentials?,
        mode: YouTubeSignInMode = .replaceActive
    ) async {
        await applyYouTubeSession(credentials, mode: mode)
        await refreshAllFeedsAfterAuthChange()
    }

    public func saveYouTubeCookie(_ cookie: String?, mode: YouTubeSignInMode = .replaceActive) async {
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            await saveYouTubeSession(YouTubeSessionCredentials(cookie: trimmed), mode: mode)
        } else {
            await saveYouTubeSession(nil, mode: mode)
        }
    }

    // MARK: - Saved Account Sessions Keychain Helpers

    private func activeAccountIndex() -> Int? {
        if let activeAccountId,
           let idx = googleAccounts.firstIndex(where: { $0.accountId == activeAccountId }) {
            return idx
        }
        return googleAccounts.isEmpty ? nil : 0
    }

    private func activeProfileIndex(in account: GoogleAccountSession) -> Int? {
        if let activeProfileId,
           let idx = account.profiles.firstIndex(where: { $0.profileId == activeProfileId }) {
            return idx
        }
        if let accActive = account.activeProfileId,
           let idx = account.profiles.firstIndex(where: { $0.profileId == accActive }) {
            return idx
        }
        return account.profiles.isEmpty ? nil : 0
    }

    private func upsertSavedAccount(from credentials: YouTubeSessionCredentials, mode: YouTubeSignInMode) {
        let normalizedSync = InnerTubeClient.normalizeDataSyncId(credentials.dataSyncId)
        let cleanPageId = credentials.pageId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePageId = (cleanPageId?.isEmpty == false) ? cleanPageId : nil
        let accountId = GoogleAccountSession.makeAccountId(cookie: credentials.cookie, dataSyncId: normalizedSync)
        let profileId = YouTubeProfile.makeProfileId(
            pageId: effectivePageId,
            dataSyncId: normalizedSync,
            name: "YouTube Music"
        )
        let defaultProfile = YouTubeProfile(
            profileId: profileId,
            name: "YouTube Music",
            handle: "",
            avatarURL: nil,
            pageId: effectivePageId,
            dataSyncId: normalizedSync,
            authUser: credentials.authUser,
            isBrandAccount: effectivePageId != nil
        )

        if let existingIdx = googleAccounts.firstIndex(where: { $0.accountId == accountId }) {
            var existing = googleAccounts[existingIdx]
            existing.cookie = credentials.cookie
            existing.visitorData = credentials.visitorData ?? existing.visitorData
            existing.clientVersion = credentials.clientVersion ?? existing.clientVersion
            if !existing.profiles.contains(where: { $0.profileId == profileId }) {
                if existing.profiles.isEmpty {
                    existing.profiles = [defaultProfile]
                } else {
                    existing.profiles.insert(defaultProfile, at: 0)
                }
            }
            existing.activeProfileId = profileId
            googleAccounts[existingIdx] = existing
            activeAccountId = existing.accountId
            activeProfileId = profileId
        } else {
            let newSession = GoogleAccountSession(
                accountId: accountId,
                cookie: credentials.cookie,
                name: "",
                email: "",
                profiles: [defaultProfile],
                activeProfileId: profileId,
                visitorData: credentials.visitorData,
                clientVersion: credentials.clientVersion
            )
            if mode == .replaceActive,
               let activeId = activeAccountId,
               let idx = googleAccounts.firstIndex(where: { $0.accountId == activeId }) {
                googleAccounts[idx] = newSession
            } else {
                googleAccounts.append(newSession)
            }
            activeAccountId = newSession.accountId
            activeProfileId = profileId
        }
        persistSavedSessions()
    }

    private func hydrateSavedSessionsIfNeeded() async {
        if hasHydratedSavedSessions { return }
        if let existingTask = savedSessionsHydrationTask {
            await existingTask.value
            return
        }
        let keychainStore = keychain
        let accountKey = Self.savedSessionsKeychainAccount
        let task = Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .userInitiated) { () -> SavedAccountSessionsSnapshot? in
                guard let raw = try? keychainStore.string(forAccount: accountKey),
                      let data = raw.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(SavedAccountSessionsSnapshot.self, from: data) else {
                    return nil
                }
                return decoded
            }.value
            guard let self else { return }
            self.applyHydratedSavedSessions(snapshot)
            self.savedSessionsHydrationTask = nil
        }
        savedSessionsHydrationTask = task
        await task.value
    }

    private func applyHydratedSavedSessions(_ snapshot: SavedAccountSessionsSnapshot?) {
        hasHydratedSavedSessions = true
        let hadPreHydrationMutation = hasModifiedSavedSessionsBeforeHydration
        hasModifiedSavedSessionsBeforeHydration = false

        if let snapshot {
            if !hadPreHydrationMutation {
                googleAccounts = snapshot.accounts
                activeAccountId = snapshot.activeAccountId ?? snapshot.accounts.first?.accountId
                activeProfileId = snapshot.activeProfileId ?? snapshot.accounts.first?.resolvedActiveProfile?.profileId
            } else {
                let existingIds = Set(googleAccounts.map(\.accountId))
                for account in snapshot.accounts where !existingIds.contains(account.accountId) {
                    googleAccounts.append(account)
                }
                if activeAccountId == nil {
                    activeAccountId = snapshot.activeAccountId ?? googleAccounts.first?.accountId
                }
                if activeProfileId == nil {
                    activeProfileId = snapshot.activeProfileId ?? googleAccounts.first?.resolvedActiveProfile?.profileId
                }
            }
        }

        if hadPreHydrationMutation {
            persistSavedSessions()
        }
    }

    private func loadSavedSessionsFromKeychain() {
        guard let raw = try? keychain.string(forAccount: Self.savedSessionsKeychainAccount),
              let data = raw.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(SavedAccountSessionsSnapshot.self, from: data) else {
            return
        }
        googleAccounts = snapshot.accounts
        activeAccountId = snapshot.activeAccountId ?? snapshot.accounts.first?.accountId
        activeProfileId = snapshot.activeProfileId ?? snapshot.accounts.first?.resolvedActiveProfile?.profileId
    }

    private func persistSavedSessions() {
        guard hasHydratedSavedSessions else {
            hasModifiedSavedSessionsBeforeHydration = true
            return
        }
        if googleAccounts.isEmpty {
            try? keychain.remove(account: Self.savedSessionsKeychainAccount)
            return
        }
        let snapshot = SavedAccountSessionsSnapshot(
            accounts: googleAccounts,
            activeAccountId: activeAccountId,
            activeProfileId: activeProfileId
        )
        if let encoded = try? JSONEncoder().encode(snapshot),
           let json = String(data: encoded, encoding: .utf8) {
            try? keychain.setString(json, forAccount: Self.savedSessionsKeychainAccount)
        }
    }

    /// Refreshes the full Home feed: `FEmusic_home` (+ automatic first continuation page if sparse)
    /// and `FEmusic_history` (Recents) in parallel, then synthesizes `topPicks`.
    public func refreshHome(force: Bool = false) async {
        if !force && isLoadingHome { return }
        if force {
            homeLoadGeneration += 1
        }
        let generation = homeLoadGeneration
        isLoadingHome = true
        lastHomeError = nil
        sessionExpiredNotice = nil
        defer {
            if generation == homeLoadGeneration {
                isLoadingHome = false
            }
        }

        let signedIn = await innerTube.isSignedIn
        if generation == homeLoadGeneration {
            isSignedInToYouTube = signedIn
        }

        async let homeResult: Result<BrowsePage, Error> = {
            do {
                return .success(try await self.innerTube.browseHome())
            } catch {
                return .failure(error)
            }
        }()

        async let historySongs: [Song] = {
            guard signedIn else { return [] }
            return (try? await self.innerTube.browseHistory()) ?? []
        }()

        let (homeOutcome, recents) = await (homeResult, historySongs)
        guard generation == homeLoadGeneration else { return }

        switch homeOutcome {
        case .success(let firstPage):
            var shelves = firstPage.shelves
            var nextToken = firstPage.continuationToken

            // YouTube Music's page 1 often returns only 2-3 shelves; pull 1 continuation immediately
            // so Home opens with a rich set of categories like Android.
            if shelves.count < 5, let token = nextToken {
                if let page2 = try? await innerTube.browseContinuation(token: token),
                   generation == homeLoadGeneration {
                    shelves = Self.mergeUniqueShelves(existing: shelves, incoming: page2.shelves)
                    nextToken = page2.continuationToken
                }
            }
            guard generation == homeLoadGeneration else { return }

            let filteredRecents = filterSongsIfNeeded(recents)
            if !filteredRecents.isEmpty {
                recentsShelf = BrowseShelf(
                    id: "recents",
                    title: "Recents",
                    items: filteredRecents.map { .song($0) },
                    layout: .list
                )
            } else {
                recentsShelf = nil
            }
            homeShelves = filterShelvesIfNeeded(shelves)
            homeContinuationToken = nextToken
            rebuildTopPicks()

        case .failure(let error):
            if let ytError = error as? InnerTubeError, ytError == .sessionExpired {
                sessionExpiredNotice = ytError.localizedDescription
            }
            lastHomeError = error.localizedDescription
        }
    }

    /// Loads the next `FEmusic_home` continuation page as the user scrolls near the bottom of Home.
    public func loadMoreHome() async {
        guard !isLoadingHome, !isLoadingMoreHome, let token = homeContinuationToken else { return }
        let generation = homeLoadGeneration
        isLoadingMoreHome = true
        defer {
            if generation == homeLoadGeneration {
                isLoadingMoreHome = false
            }
        }

        do {
            let nextPage = try await innerTube.browseContinuation(token: token)
            guard generation == homeLoadGeneration else { return }
            homeShelves = Self.mergeUniqueShelves(
                existing: homeShelves,
                incoming: filterShelvesIfNeeded(nextPage.shelves)
            )
            homeContinuationToken = nextPage.continuationToken
            rebuildTopPicks()
        } catch {
            // Stop retrying a broken continuation token until the next full refresh.
            if generation == homeLoadGeneration {
                homeContinuationToken = nil
            }
        }
    }

    public func refreshExplore(force: Bool = false) async {
        if !force && isLoadingExplore { return }
        if force {
            exploreLoadGeneration += 1
        }
        let generation = exploreLoadGeneration
        isLoadingExplore = true
        defer {
            if generation == exploreLoadGeneration {
                isLoadingExplore = false
            }
        }

        async let explorePage: BrowsePage? = try? await innerTube.browseExplore()
        async let moods: [MoodGenreSection]? = try? await innerTube.browseMoodAndGenres()

        let (page, moodSections) = await (explorePage, moods)
        guard generation == exploreLoadGeneration else { return }

        if let page {
            exploreShelves = filterShelvesIfNeeded(page.shelves)
        }
        if let moodSections, !moodSections.isEmpty {
            moodGenreSections = moodSections
        }
        rebuildTopPicks()
    }

    /// Applies content language/region overrides to `InnerTubeClient` and clears cached mood shelves.
    public func applyContentLocale(language: String, region: String) async {
        await innerTube.setContentLocale(language: language, region: region)
        moodCategoryCache.removeAll()
    }

    /// Fetches playlist shelves for a specific Mood or Genre category, caching results in memory.
    public func browseMoodCategory(browseId: String = TopPickMood.categoryBrowseId, params: String?) async throws -> [BrowseShelf] {
        let cacheKey = "\(browseId):\(params ?? "")"
        if let cached = moodCategoryCache[cacheKey] {
            return filterShelvesIfNeeded(cached)
        }
        let page = try await innerTube.browse(browseId: browseId, params: params)
        if moodCategoryCache.count >= 48 {
            moodCategoryCache.removeAll()
        }
        moodCategoryCache[cacheKey] = page.shelves
        return filterShelvesIfNeeded(page.shelves)
    }

    public func browseCollection(browseId: String, params: String? = nil) async throws -> BrowsePage {
        let page = try await innerTube.browse(browseId: browseId, params: params)
        return filterPageIfNeeded(page)
    }

    /// Collects all unique `MPREb*` album/single release items referenced by an artist page's shelves.
    public nonisolated static func collectArtistReleases(from shelves: [BrowseShelf]) -> [BrowseCollection] {
        var seen: Set<String> = []
        var releases: [BrowseCollection] = []
        for shelf in shelves {
            for item in shelf.items {
                if case .collection(let col) = item,
                   col.browseId.hasPrefix("MPREb"),
                   seen.insert(col.browseId).inserted {
                    releases.append(col)
                }
            }
        }
        return releases
    }

    /// Merges base artist songs with tracks hydrated from album/single releases, deduplicating by `videoId`
    /// and backfilling missing track artwork from the parent release thumbnail.
    public nonisolated static func mergeDiscographyTracks(
        baseSongs: [Song],
        releases: [BrowseCollection],
        tracksByReleaseId: [String: [Song]]
    ) -> [Song] {
        var merged: [Song] = []
        var seen: Set<String> = []
        for song in baseSongs where seen.insert(song.videoId).inserted {
            merged.append(song)
        }
        for release in releases {
            guard let tracks = tracksByReleaseId[release.browseId] else { continue }
            for track in tracks where seen.insert(track.videoId).inserted {
                if track.thumbnailURL == nil, let releaseThumb = release.thumbnailURL {
                    merged.append(Song(
                        videoId: track.videoId,
                        title: track.title,
                        artist: track.artist,
                        thumbnailURL: releaseThumb,
                        durationSeconds: track.durationSeconds,
                        artistId: track.artistId,
                        artists: track.artists,
                        albumId: track.albumId ?? release.browseId,
                        albumName: track.albumName ?? release.title,
                        albumArtist: track.albumArtist,
                        genre: track.genre,
                        trackNumber: track.trackNumber,
                        discNumber: track.discNumber,
                        year: track.year,
                        isVideo: track.isVideo,
                        isVideoOrigin: track.isVideoOrigin,
                        isExplicit: track.isExplicit,
                        setVideoId: track.setVideoId,
                        queueTier: track.queueTier,
                        queueEntryId: track.queueEntryId,
                        radioName: track.radioName,
                        localURL: track.localURL,
                        sourceKind: track.sourceKind
                    ))
                } else {
                    merged.append(track)
                }
            }
        }
        return merged
    }

    /// Hydrates an artist's full song discography across their `MPREb*` albums/singles (plus any
    /// discography "See all" shelves) with bounded 4-way concurrency, progressive `onBatch` updates,
    /// strict `CancellationError` propagation, and bounded cache hygiene (partial failures are never cached).
    private static let maxHydratedArtistReleases = 80

    public func hydrateArtistAllSongs(
        browseId: String,
        baseSongs: [Song],
        shelves: [BrowseShelf],
        onBatch: @escaping @MainActor ([Song]) -> Void
    ) async -> [Song] {
        guard !isLocalOnlyMode else {
            return filterSongsIfNeeded(baseSongs)
        }
        if let cached = artistDiscographyCache[browseId], !cached.isEmpty {
            let filtered = filterSongsIfNeeded(cached)
            onBatch(filtered)
            return filtered
        }

        // 1. Expand any discography shelf that has a "See all" browse endpoint so full album/single
        //    catalogs beyond the initial preview carousel are discovered.
        var expandedShelves = shelves
        var anyFailed = false
        for shelf in shelves {
            guard !Task.isCancelled else { return filterSongsIfNeeded(baseSongs) }
            let shelfHasReleases = shelf.items.contains { item in
                if case .collection(let c) = item { return c.browseId.hasPrefix("MPREb") }
                return false
            }
            if shelfHasReleases, let moreId = shelf.moreBrowseId, !moreId.isEmpty {
                do {
                    let morePage = try await innerTube.browse(browseId: moreId, params: shelf.moreParams)
                    expandedShelves.append(contentsOf: morePage.shelves)
                } catch is CancellationError {
                    return filterSongsIfNeeded(baseSongs)
                } catch {
                    anyFailed = true
                }
            }
        }

        let allReleases = Self.collectArtistReleases(from: expandedShelves)
        let releases = Array(allReleases.prefix(Self.maxHydratedArtistReleases))
        guard !releases.isEmpty else {
            return filterSongsIfNeeded(baseSongs)
        }

        var tracksByReleaseId: [String: [Song]] = [:]
        var nextIndex = 0
        let maxConcurrency = 4
        let client = self.innerTube
        var releasesSinceLastEmit = 0
        var lastEmitTime = ContinuousClock.now
        var hasUnemittedTracks = false

        await withTaskGroup(of: (String, Result<[Song], Error>).self) { group in
            func enqueueNext() {
                guard nextIndex < releases.count else { return }
                let release = releases[nextIndex]
                nextIndex += 1
                group.addTask {
                    do {
                        let page = try await client.browse(browseId: release.browseId)
                        let songs: [Song] = page.shelves.flatMap { shelf in
                            shelf.items.compactMap { item -> Song? in
                                if case .song(let s) = item { return s }
                                return nil
                            }
                        }
                        return (release.browseId, .success(songs))
                    } catch {
                        return (release.browseId, .failure(error))
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, releases.count) {
                enqueueNext()
            }

            while let (releaseId, result) = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                switch result {
                case .success(let fetched):
                    tracksByReleaseId[releaseId] = fetched
                    if !fetched.isEmpty {
                        releasesSinceLastEmit += 1
                        hasUnemittedTracks = true
                        let now = ContinuousClock.now
                        if releasesSinceLastEmit >= 4 || (now - lastEmitTime) >= .milliseconds(250) {
                            let merged = Self.mergeDiscographyTracks(
                                baseSongs: baseSongs,
                                releases: releases,
                                tracksByReleaseId: tracksByReleaseId
                            )
                            onBatch(filterSongsIfNeeded(merged))
                            releasesSinceLastEmit = 0
                            lastEmitTime = now
                            hasUnemittedTracks = false
                        }
                    }
                case .failure(let error):
                    if error is CancellationError {
                        group.cancelAll()
                        return
                    }
                    anyFailed = true
                }
                enqueueNext()
            }
        }

        guard !Task.isCancelled else { return filterSongsIfNeeded(baseSongs) }
        let finalUnfiltered = Self.mergeDiscographyTracks(
            baseSongs: baseSongs,
            releases: releases,
            tracksByReleaseId: tracksByReleaseId
        )
        let finalFiltered = filterSongsIfNeeded(finalUnfiltered)
        if hasUnemittedTracks {
            onBatch(finalFiltered)
        }
        if !anyFailed && !finalUnfiltered.isEmpty && allReleases.count <= Self.maxHydratedArtistReleases {
            if artistDiscographyCache.count >= Self.maxArtistDiscographyCache {
                artistDiscographyCache.removeAll()
            }
            artistDiscographyCache[browseId] = finalUnfiltered
        }
        return finalFiltered
    }

    /// Loads YouTube Music's signed-in Library feeds (`VLLM` Liked Music, `FEmusic_liked_videos` Songs,
    /// Playlists, Albums, Artists, Subscriptions, Podcasts).
    public func loadLibrary(force: Bool = false) async {
        if !force && isLoadingLibrary { return }
        if !force && (!libraryShelves.isEmpty || !youtubeLikedSongs.isEmpty || !librarySongs.isEmpty) { return }
        if force {
            libraryLoadGeneration += 1
        }
        let generation = libraryLoadGeneration
        let signedIn = await innerTube.isSignedIn
        if generation == libraryLoadGeneration {
            isSignedInToYouTube = signedIn
        }
        guard signedIn else {
            if generation == libraryLoadGeneration {
                libraryShelves = []
                youtubeLikedSongs = []
                youtubeLikedSongIds = []
                librarySongs = []
                likedContinuationToken = nil
                libraryError = nil
                isLoadingLibrary = false
            }
            return
        }

        isLoadingLibrary = true
        libraryError = nil
        defer {
            if generation == libraryLoadGeneration {
                isLoadingLibrary = false
            }
        }
        do {
            let result = try await innerTube.browseLibraryFeeds()
            guard generation == libraryLoadGeneration else { return }
            libraryShelves = result.shelves
            youtubeLikedSongs = result.likedSongs
            youtubeLikedSongIds = Set(result.likedSongs.map(\.videoId))
            librarySongs = result.librarySongs
            likedContinuationToken = result.likedContinuationToken
            sessionExpiredNotice = nil
        } catch {
            guard generation == libraryLoadGeneration else { return }
            if let ytError = error as? InnerTubeError, ytError == .sessionExpired {
                sessionExpiredNotice = ytError.localizedDescription
            }
            libraryError = error.localizedDescription
        }
    }

    /// Appends the next continuation page of `VLLM` Liked Music songs.
    public func loadMoreLikedSongs() async {
        guard !isLoadingMoreLikedSongs, let token = likedContinuationToken, !token.isEmpty else { return }
        let generation = libraryLoadGeneration
        isLoadingMoreLikedSongs = true
        defer {
            if generation == libraryLoadGeneration {
                isLoadingMoreLikedSongs = false
            }
        }
        do {
            let page = try await innerTube.browsePlaylistContinuation(token: token)
            guard generation == libraryLoadGeneration else { return }
            var seen = youtubeLikedSongIds
            var merged = youtubeLikedSongs
            var addedAny = false
            for song in page.songs where seen.insert(song.videoId).inserted {
                merged.append(song)
                addedAny = true
            }
            youtubeLikedSongs = merged
            youtubeLikedSongIds = seen
            likedContinuationToken = (addedAny && page.continuationToken != token) ? page.continuationToken : nil
        } catch {
            if generation == libraryLoadGeneration {
                likedContinuationToken = nil
            }
        }
    }

    /// Result of saving an imported playlist (either to YouTube Music or locally on device).
    public struct PlaylistImportSaveResult: Sendable, Equatable {
        public let browseId: String
        public let title: String
        public let savedLocally: Bool
        public let addedCount: Int
        public let partialFailure: Bool
        public let collection: BrowseCollection?
        public let localPlaylist: ImportedLocalPlaylist?

        public init(
            browseId: String,
            title: String,
            savedLocally: Bool,
            addedCount: Int,
            partialFailure: Bool = false,
            collection: BrowseCollection? = nil,
            localPlaylist: ImportedLocalPlaylist? = nil
        ) {
            self.browseId = browseId
            self.title = title
            self.savedLocally = savedLocally
            self.addedCount = addedCount
            self.partialFailure = partialFailure
            self.collection = collection
            self.localPlaylist = localPlaylist
        }
    }

    /// Creates a new YouTube Music playlist matching Android `MainViewModel.createPlaylist`:
    /// sends `privacyStatus` + initial batch of up to 50 `videoIds`, chunks any remainder in 50s,
    /// optimistically prepends the new playlist to the Library `Playlists` shelf, and triggers a background refresh.
    @discardableResult
    public func createYouTubePlaylist(
        title: String,
        privacy: PlaylistPrivacy = .private,
        description: String = "",
        songs: [Song] = []
    ) async throws -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "New playlist" : trimmed

        var seenIds = Set<String>()
        let uniqueSongs = songs.filter { song in
            !song.videoId.isEmpty && seenIds.insert(song.videoId).inserted
        }
        let initialBatch = Array(uniqueSongs.prefix(50))
        let createdId = try await innerTube.createPlaylist(
            title: resolvedTitle,
            description: description,
            privacyStatus: privacy.apiValue,
            videoIds: initialBatch.map(\.videoId)
        )
        guard let createdId, !createdId.isEmpty else {
            return nil
        }

        let canonicalId = InnerTubeClient.canonicalPlaylistId(createdId)
        var acceptedSongs = initialBatch
        if uniqueSongs.count > 50 {
            let remainder = Array(uniqueSongs.dropFirst(50))
            var offset = 0
            while offset < remainder.count {
                let end = min(offset + 50, remainder.count)
                let chunk = Array(remainder[offset..<end])
                try await innerTube.addSongsToPlaylist(
                    playlistId: canonicalId,
                    videoIds: chunk.map(\.videoId)
                )
                acceptedSongs.append(contentsOf: chunk)
                offset = end
            }
        }

        _ = publishCreatedPlaylist(
            playlistId: canonicalId,
            title: resolvedTitle,
            songs: acceptedSongs
        )

        Task { [weak self] in
            await self?.loadLibrary(force: true)
        }
        return canonicalId
    }

    /// Saves imported tracks to YouTube Music when signed in (chunked in 50s, matching Android
    /// `MainViewModel.createPlaylistWithVideoIds`), falling back to `importedPlaylists` on-device
    /// when signed out or if YouTube Music creation fails.
    public func createPlaylistWithImportedSongs(
        title: String,
        privacy: PlaylistPrivacy,
        songs: [Song]
    ) async -> PlaylistImportSaveResult {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "New playlist" : trimmed

        var seenIds = Set<String>()
        let uniqueSongs = songs.filter { song in
            !song.videoId.isEmpty && seenIds.insert(song.videoId).inserted
        }

        if isSignedInToYouTube && !uniqueSongs.isEmpty {
            let initialBatch = Array(uniqueSongs.prefix(50))
            do {
                if let createdId = try await innerTube.createPlaylist(
                    title: resolvedTitle,
                    description: "",
                    privacyStatus: privacy.apiValue,
                    videoIds: initialBatch.map(\.videoId)
                ), !createdId.isEmpty {
                    let canonicalId = InnerTubeClient.canonicalPlaylistId(createdId)
                    var acceptedSongs = initialBatch
                    var partialFailure = false
                    if uniqueSongs.count > 50 {
                        let remainder = Array(uniqueSongs.dropFirst(50))
                        var offset = 0
                        while offset < remainder.count {
                            let end = min(offset + 50, remainder.count)
                            let chunk = Array(remainder[offset..<end])
                            do {
                                try await innerTube.addSongsToPlaylist(
                                    playlistId: canonicalId,
                                    videoIds: chunk.map(\.videoId)
                                )
                                acceptedSongs.append(contentsOf: chunk)
                            } catch {
                                partialFailure = true
                            }
                            offset = end
                        }
                    }

                    let collection = publishCreatedPlaylist(
                        playlistId: canonicalId,
                        title: resolvedTitle,
                        songs: acceptedSongs
                    )
                    Task { [weak self] in
                        await self?.loadLibrary(force: true)
                    }
                    return PlaylistImportSaveResult(
                        browseId: collection.browseId,
                        title: resolvedTitle,
                        savedLocally: false,
                        addedCount: acceptedSongs.count,
                        partialFailure: partialFailure,
                        collection: collection
                    )
                }
            } catch {
                // Fall through to local on-device storage matching Android `LocalPlaylistStore` fallback.
            }
        }

        let local = importedPlaylists.savePlaylist(title: resolvedTitle, songs: uniqueSongs)
        return PlaylistImportSaveResult(
            browseId: local.browseId,
            title: local.title,
            savedLocally: true,
            addedCount: local.songs.count,
            localPlaylist: local
        )
    }

    /// Optimistically prepends an acknowledged newly created YouTube Music playlist to the Library `Playlists` shelf
    /// and seeds `playlistMembership` so UI and duplicate checks update immediately.
    @discardableResult
    public func publishCreatedPlaylist(
        playlistId: String,
        title: String,
        songs: [Song] = []
    ) -> BrowseCollection {
        let canonicalId = InnerTubeClient.canonicalPlaylistId(playlistId)
        let browseId = "VL\(canonicalId)"
        let subtitle: String
        if songs.isEmpty {
            subtitle = ""
        } else if songs.count == 1 {
            subtitle = "1 song"
        } else {
            subtitle = "\(songs.count) songs"
        }
        let collection = BrowseCollection(
            browseId: browseId,
            title: title,
            subtitle: subtitle,
            thumbnailURL: songs.first?.thumbnailURL,
            kind: .playlist
        )

        recordPlaylistMembership(playlistId: canonicalId, songs: songs)

        let newItem = BrowseItem.collection(collection)
        if let idx = libraryShelves.firstIndex(where: { $0.id == "FEmusic_liked_playlists" }) {
            let existing = libraryShelves[idx]
            let filtered = existing.items.filter { item in
                if case .collection(let c) = item {
                    return InnerTubeClient.canonicalPlaylistId(c.browseId) != canonicalId
                }
                return true
            }
            libraryShelves[idx] = BrowseShelf(
                id: existing.id,
                title: existing.title,
                items: [newItem] + filtered,
                layout: existing.layout,
                moreBrowseId: existing.moreBrowseId,
                moreParams: existing.moreParams
            )
        } else {
            let shelf = BrowseShelf(
                id: "FEmusic_liked_playlists",
                title: "Playlists",
                items: [newItem],
                layout: .carousel,
                moreBrowseId: "FEmusic_liked_playlists"
            )
            libraryShelves.insert(shelf, at: 0)
        }
        return collection
    }

    /// Combines Recents + Home shelves + optional Explore supplements (Top Songs, Trending)
    /// filtered and ordered via Android's `HomeSections.arrange`.
    public func arrangedHomeShelves(overrides: [String: Bool], hideVideos: Bool) -> [BrowseShelf] {
        var combined: [BrowseShelf] = []
        if let recentsShelf {
            combined.append(recentsShelf)
        }
        combined.append(contentsOf: homeShelves)

        // Include Explore's Top Songs & Trending shelves as optional Home supplements (matching Android).
        for shelf in exploreShelves {
            let key = shelf.sectionKey
            if key == HomeSections.topSongs || key == HomeSections.trending {
                combined.append(shelf)
            }
        }

        return HomeFeedArranger.arrange(
            shelves: combined,
            overrides: overrides,
            hideVideos: hideVideos
        )
    }

    private func rebuildTopPicks() {
        var picks: [TopPick] = []
        var usedImages: Set<String> = []

        func normalizedArtKey(_ url: URL?) -> String? {
            guard let raw = url?.absoluteString, !raw.isEmpty else { return nil }
            let withoutEq = raw.components(separatedBy: "=").first ?? raw
            return withoutEq.components(separatedBy: "?").first ?? withoutEq
        }

        let allShelves = homeShelves + exploreShelves

        // 1. Latest Release / New Albums card
        let releaseShelf = allShelves.first {
            let lower = $0.title.lowercased()
            return lower.contains("new release") || lower.contains("albums") || lower.contains("fresh")
        }
        if let releaseCol = releaseShelf?.items.compactMap({ item -> BrowseCollection? in
            if case .collection(let c) = item, c.kind == .album { return c }
            return nil
        }).first {
            if let key = normalizedArtKey(releaseCol.thumbnailURL) { usedImages.insert(key) }
            picks.append(TopPick(
                id: "release:\(releaseCol.browseId)",
                kind: .latestRelease,
                eyebrow: "New Release",
                title: releaseCol.title,
                subtitle: releaseCol.subtitle,
                thumbnailURL: releaseCol.thumbnailURL,
                browseId: releaseCol.browseId
            ))
        }

        // 2. Song Recommendations (from Quick Picks / Mixed / Daily Discover / Recents)
        let songPool: [Song] = (homeShelves.flatMap(\.items) + (recentsShelf?.items ?? [])).compactMap { item in
            if case .song(let s) = item { return s }
            return nil
        }
        var songPicksAdded = 0
        for song in songPool where songPicksAdded < 2 {
            let artKey = normalizedArtKey(song.thumbnailURL)
            if let artKey, !usedImages.insert(artKey).inserted { continue }
            picks.append(TopPick(
                id: "song:\(song.videoId)",
                kind: .relatedSong,
                eyebrow: "Picked for You",
                title: song.title,
                subtitle: song.artist,
                thumbnailURL: song.thumbnailURL,
                songs: [song] + songPool.filter { $0.videoId != song.videoId }.prefix(15)
            ))
            songPicksAdded += 1
        }

        // 3. Artist & Similar / Featured Playlists
        let collectionPool: [BrowseCollection] = allShelves.flatMap(\.items).compactMap { item in
            if case .collection(let c) = item { return c }
            return nil
        }
        let artistOrMixPool = collectionPool.filter { $0.kind == .artist } + collectionPool.filter { $0.kind == .playlist }
        var artistPicksAdded = 0
        for col in artistOrMixPool where artistPicksAdded < 2 {
            let artKey = normalizedArtKey(col.thumbnailURL)
            if let artKey, !usedImages.insert(artKey).inserted { continue }
            picks.append(TopPick(
                id: "artist:\(col.browseId)",
                kind: .artistAndSimilar,
                eyebrow: col.kind == .artist ? "Artist Spotlight" : "Made for You",
                title: col.title,
                subtitle: col.subtitle,
                thumbnailURL: col.thumbnailURL,
                browseId: col.browseId,
                isArtistCollection: col.kind == .artist
            ))
            artistPicksAdded += 1
        }

        topPicks = picks
    }

    private static func mergeUniqueShelves(existing: [BrowseShelf], incoming: [BrowseShelf]) -> [BrowseShelf] {
        var result = existing
        var seen = Set(existing.map { "\($0.sectionKey)|\($0.title.lowercased())" })
        for shelf in incoming {
            let key = "\(shelf.sectionKey)|\(shelf.title.lowercased())"
            if seen.insert(key).inserted {
                result.append(shelf)
            }
        }
        return result
    }

    // MARK: - Unified Multi-Source Search

    public enum SearchScope: String, CaseIterable, Identifiable, Sendable {
        case youtube = "YouTube Music"
        case jiosaavn = "JioSaavn"
        case addons = "Add-ons"
        case local = "Local"

        public var id: String { rawValue }
    }

    public func search(query: String, scope: SearchScope) async -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        switch scope {
        case .youtube:
            // Prefer YouTube Music's Songs filter so artist-name and artist+track searches return clean playable songs.
            var songs: [Song] = []
            if let songsPage = try? await innerTube.search(
                query: trimmed,
                params: InnerTubeClient.songsSearchParams
            ) {
                songs = Self.extractUniqueSongs(from: songsPage)
            }
            // Fall back to unfiltered search (Top Result + itemSectionRenderer rows) if the Songs filter returned empty.
            if songs.isEmpty, let allPage = try? await innerTube.search(query: trimmed) {
                songs = Self.extractUniqueSongs(from: allPage)
            }
            return filterSongsIfNeeded(songs)
        case .jiosaavn:
            return filterSongsIfNeeded(await jioSaavn.searchSongs(query: trimmed, limit: 20))
        case .addons:
            var results: [Song] = []
            for config in addons where config.enabled {
                let client = clientFor(config)
                if let tracks = try? await client.search(query: trimmed, configId: config.id) {
                    results.append(contentsOf: tracks)
                }
            }
            return filterSongsIfNeeded(results)
        case .local:
            return []
        }
    }

    public func searchSuggestions(for query: String) async -> [String] {
        await innerTube.searchSuggestions(query: query)
    }

    public func searchTypeahead(for query: String) async -> SearchTypeaheadResult {
        let raw = await innerTube.searchTypeahead(query: query)
        guard hideExplicitContent else { return raw }
        let filteredItems = raw.items.filter { item in
            if case .song(let song) = item { return !song.isExplicit }
            return true
        }
        return SearchTypeaheadResult(queries: raw.queries, items: filteredItems)
    }

    public func searchRich(query: String, filter: InnerTubeSearchFilter = .all) async -> OnlineSearchResults {
        (try? await searchRichChecked(query: query, filter: filter)) ?? OnlineSearchResults()
    }

    public func searchRichContinuation(token: String, includeVideos: Bool = false) async throws -> OnlineSearchResults {
        let results = try await innerTube.searchRichContinuation(token: token, includeVideos: includeVideos)
        return filterSearchResultsIfNeeded(results)
    }

    /// Checked non-YouTube search that throws if every enabled add-on fails, rather than silently returning empty.
    public func searchScopeChecked(query: String, scope: SearchScope) async throws -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        switch scope {
        case .jiosaavn:
            return filterSongsIfNeeded(await jioSaavn.searchSongs(query: trimmed, limit: 20))
        case .addons:
            let enabled = addons.filter(\.enabled)
            guard !enabled.isEmpty else { return [] }
            var results: [Song] = []
            var firstError: Error?
            var succeededAny = false
            for config in enabled {
                let client = clientFor(config)
                do {
                    let tracks = try await client.search(query: trimmed, configId: config.id)
                    succeededAny = true
                    results.append(contentsOf: tracks)
                } catch {
                    if error is CancellationError { throw error }
                    if firstError == nil { firstError = error }
                }
            }
            if !succeededAny, let firstError {
                throw firstError
            }
            return filterSongsIfNeeded(results)
        case .youtube, .local:
            return await search(query: trimmed, scope: scope)
        }
    }

    /// Like `searchRich`, but a network/server failure is thrown instead of looking like "no results".
    /// One automatic retry covers cold-start timeouts; cancellation is never retried.
    public func searchRichChecked(query: String, filter: InnerTubeSearchFilter = .all) async throws -> OnlineSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return OnlineSearchResults() }
        do {
            return filterSearchResultsIfNeeded(try await innerTube.searchRich(query: trimmed, filter: filter))
        } catch {
            if Self.isRetryableSearchError(error) {
                try await Task.sleep(for: .milliseconds(600))
                return filterSearchResultsIfNeeded(try await innerTube.searchRich(query: trimmed, filter: filter))
            }
            throw error
        }
    }

    nonisolated static func isRetryableSearchError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled, .notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed, .badURL, .unsupportedURL:
                return false
            default:
                return true
            }
        }
        if let tube = error as? InnerTubeError {
            switch tube {
            case .httpStatus(let code): return code >= 500 || code == 429
            case .invalidJSON: return true
            case .invalidURL, .sessionExpired, .unplayable: return false
            }
        }
        return false
    }

    private static func extractUniqueSongs(from page: BrowsePage) -> [Song] {
        var seenVideoIds: Set<String> = []
        var songs: [Song] = []
        for shelf in page.shelves {
            for item in shelf.items {
                if case .song(let song) = item, seenVideoIds.insert(song.videoId).inserted {
                    songs.append(song)
                }
            }
        }
        return songs
    }

    // MARK: - Unified Stream Resolution for Playback & Downloads

    /// Maps ReChord's streaming quality & Atmos toggles into Open Add-on quality tier identifiers.
    nonisolated public static func addonQualityTier(
        for quality: StreamingAudioQuality,
        dolbyAtmos: Bool = false
    ) -> String {
        if dolbyAtmos { return "ATMOS" }
        switch quality {
        case .auto, .high: return "HI_RES_LOSSLESS"
        case .medium: return "HIGH"
        case .low: return "LOW"
        }
    }

    public func resolvePlayableStream(
        for song: Song,
        directSourceStream: Bool = true,
        qualityTier: String = "LOSSLESS",
        inParty: Bool = false,
        preferAudioOnly: Bool = false,
        ignoreExistingDownload: Bool = false
    ) async throws -> ResolvedStream {
        // 1. Offline downloaded copy always wins for playback (zero network, CoreAudio AVAudioEngine path),
        //    unless explicitly bypassed by re-download resolution.
        if !ignoreExistingDownload,
           let downloaded = downloads.localSong(for: song.videoId),
           let localURL = downloaded.localURL {
            let ext = localURL.pathExtension.lowercased()
            let inferredMimeType: String = {
                switch ext {
                case "webm": return "audio/webm"
                case "flac": return "audio/flac"
                case "mp3": return "audio/mpeg"
                case "wav": return "audio/wav"
                case "m4a", "mp4": return "audio/mp4"
                default: return ""
                }
            }()
            let inferredCodec: String = {
                if let existing = downloaded.codecName, !existing.isEmpty { return existing }
                switch ext {
                case "webm": return "OPUS"
                case "flac": return "FLAC"
                case "mp3": return "MP3"
                case "wav": return "WAV"
                default: return "M4A"
                }
            }()
            return ResolvedStream(
                url: localURL,
                mimeType: inferredMimeType,
                codecName: inferredCodec,
                bitrateKbps: downloaded.bitrateKbps ?? 320,
                sampleRateHz: downloaded.sampleRateHz,
                bitDepth: downloaded.bitDepth,
                sourceKind: .download,
                sourceName: "Downloads"
            )
        }

        // Defense-in-depth: never resolve or stream online sources while App Mode is Local Only.
        if isLocalOnlyMode {
            throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
        }

        // 2. Dispatch by source kind
        switch song.sourceKind {
        case .jiosaavn:
            if let stream = await jioSaavn.resolveStream(saavnSongId: song.videoId) {
                return stream
            }
            throw InnerTubeError.unplayable("JioSaavn did not return a playable stream for \(song.title).")

        case .qobuz:
            let preferLossless = qualityTier != "LOW"
            if let direct = await qobuz.resolveTrackById(
                song.videoId,
                requestedTier: preferLossless ? qobuz.preferredQuality : .mp3_320
            ) {
                return direct
            }
            throw InnerTubeError.unplayable("Qobuz did not return a playable stream for \(song.title).")

        case .addon:
            let parts = song.videoId.split(separator: ":", maxSplits: 2)
            if parts.count == 3, let config = addons.first(where: { $0.id == String(parts[1]) }) {
                return try await clientFor(config).resolveStream(
                    trackId: String(parts[2]),
                    tier: config.preferredQuality ?? qualityTier,
                    addonName: config.name
                )
            }
            throw AddonError.invalidBaseURL

        case .webdav, .jellyfin, .smb, .local, .download:
            throw InnerTubeError.unplayable("Track source '\(song.sourceKind.rawValue)' is resolved directly outside YouTube Music.")

        default:
            // User-selected music video (when Prefer Music-Only is OFF) stays on its exact video upload
            // instead of being swapped to an audio-only add-on or catalog ATV track (Android parity).
            let keepAsMusicVideo = song.isVideo && !preferAudioOnly
            // Direct Source Stream: prioritize Qobuz (when signed in & enabled), then enabled add-ons,
            // ahead of YouTube Music Opus whenever playing an audio track outside a Listen Together party.
            if directSourceStream && !inParty && !keepAsMusicVideo {
                if qobuzEnabled && qobuz.isSignedIn && qobuz.canStream {
                    let preferLossless = qualityTier != "LOW"
                    if let qobuzStream = await qobuz.resolveDirectStream(
                        for: song,
                        qobuzEnabled: qobuzEnabled,
                        preferLossless: preferLossless
                    ) {
                        return qobuzStream
                    }
                }
                let activeAddons = addons.filter(\.enabled)
                if !activeAddons.isEmpty {
                    if let direct = await resolveFromEnabledAddons(
                        for: song,
                        addons: activeAddons,
                        qualityTier: qualityTier,
                        timeoutSeconds: 18
                    ) {
                        return direct
                    }
                }
            }
            return try await resolveYouTubeFallback(
                for: song,
                includeVideo: keepAsMusicVideo,
                preferAudioOnly: preferAudioOnly,
                preferOpus: true
            )
        }
    }

    /// YouTube Music stream resolution matching Android StreamResolver & MusicOnlyPlayback parity:
    /// - Always prefers Opus (`itag 251` WebM/Opus or `itag 774` MP4/Opus) ahead of AAC.
    /// - Audio tracks (`!song.isVideo`) resolve audio-only Opus without fetching video renditions.
    /// - Music videos (`song.isVideo`) stay as their selected video ONLY when `preferAudioOnly == false`
    ///   (user explicitly picked a music video on a playlist or in a video-seeded queue). When
    ///   `preferAudioOnly == true`, swaps to the paired `MUSIC_VIDEO_TYPE_ATV` catalog audio track first.
    public func resolveYouTubeFallback(
        for song: Song,
        includeVideo: Bool = false,
        preferAudioOnly: Bool = false,
        preferOpus: Bool = true,
        maxKbps: Int = Int.max,
        bypassCache: Bool = false
    ) async throws -> ResolvedStream {
        if isLocalOnlyMode {
            throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
        }
        var targetVideoId = song.videoId
        let shouldSwapToCatalogAudio = song.isVideo && preferAudioOnly && !includeVideo
        if shouldSwapToCatalogAudio,
           let page = try? await innerTube.watchRadioQueue(seedVideoId: song.videoId, preferAudio: true),
           let pairedAudio = page.songs.first,
           !pairedAudio.isVideo,
           pairedAudio.videoId != song.videoId,
           QueueBuilder.isSameRecording(song, pairedAudio) {
            targetVideoId = pairedAudio.videoId
        }
        if bypassCache {
            await streamResolver.invalidate(videoId: targetVideoId)
        }
        let base = try await streamResolver.resolve(
            videoId: targetVideoId,
            maxKbps: maxKbps,
            includeVideo: includeVideo,
            preferOpus: preferOpus
        )
        return ResolvedStream(
            url: base.url,
            headers: base.headers,
            mimeType: base.mimeType,
            codecName: base.codecName,
            bitrateKbps: base.bitrateKbps,
            sampleRateHz: base.sampleRateHz,
            bitDepth: base.bitDepth,
            contentLength: base.contentLength,
            expiresAt: base.expiresAt,
            sourceKind: .youtube,
            sourceName: "YouTube Music",
            videoURL: base.videoURL,
            videoHeaders: base.videoHeaders,
            resolvedAuthor: base.resolvedAuthor,
            resolvedTitle: base.resolvedTitle
        )
    }

    /// Last-resort MP4/AAC YouTube fallback if a progressive WebM/Opus stream fails to decode on a track.
    public func resolveYouTubeMP4Fallback(
        for song: Song,
        includeVideo: Bool = false,
        preferAudioOnly: Bool = false,
        bypassCache: Bool = false
    ) async throws -> ResolvedStream {
        try await resolveYouTubeFallback(
            for: song,
            includeVideo: includeVideo,
            preferAudioOnly: preferAudioOnly,
            preferOpus: false,
            bypassCache: bypassCache
        )
    }

    /// On-demand video stream lookup used strictly when the user turns Music Video mode ON.
    public func resolveVideoStream(for song: Song) async -> (url: URL, headers: [String: String])? {
        guard !isLocalOnlyMode, song.sourceKind == .youtube else { return nil }
        return await streamResolver.resolveVideoOnly(videoId: song.videoId)
    }

    /// Finds the official Music Video counterpart (`toVideo == true`) or audio-only catalog track
    /// (`toVideo == false`) for an online YouTube track (Android `Convert to video` / `Convert to audio` parity).
    public func findCounterpartMediaVersion(for song: Song, toVideo: Bool) async -> Song? {
        guard !isLocalOnlyMode, song.isYouTubeTrack else { return nil }
        if toVideo {
            if await resolveVideoStream(for: song) != nil {
                return Song(
                    videoId: song.videoId,
                    title: song.title,
                    artist: song.artist,
                    thumbnailURL: song.thumbnailURL,
                    durationSeconds: song.durationSeconds,
                    artistId: song.artistId,
                    artists: song.artists,
                    albumId: song.albumId,
                    albumName: song.albumName,
                    albumArtist: song.albumArtist,
                    genre: song.genre,
                    trackNumber: song.trackNumber,
                    discNumber: song.discNumber,
                    year: song.year,
                    isVideo: true,
                    isVideoOrigin: true,
                    isExplicit: song.isExplicit,
                    setVideoId: song.setVideoId,
                    queueTier: song.queueTier,
                    queueEntryId: song.queueEntryId,
                    radioName: song.radioName,
                    localURL: song.localURL,
                    sourceKind: song.sourceKind
                )
            }
        }

        let query = "\(song.title) \(song.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let hits = await search(query: query, scope: .youtube)
        let matchingKind = hits.filter { candidate in
            candidate.isYouTubeTrack && candidate.isVideo == toVideo
        }
        if let best = matchingKind.first(where: {
            $0.videoId != song.videoId
                && $0.title.localizedCaseInsensitiveContains(song.title)
        }) ?? matchingKind.first(where: { $0.videoId != song.videoId }) {
            return best
        }
        return nil
    }

    /// Resolves metadata for a single YouTube Music track ID opened from a `rechord://track/<id>` deep link.
    /// Returns `nil` in `Local Only` mode or when cancelled so no stale online tracks are emitted.
    public func resolveSongForDeepLink(videoId: String) async -> Song? {
        let cleanId = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLocalOnlyMode, !cleanId.isEmpty else { return nil }
        if let page = try? await innerTube.watchRadioQueue(seedVideoId: cleanId, preferAudio: true) {
            guard !Task.isCancelled, !isLocalOnlyMode else { return nil }
            if let exact = page.songs.first(where: { $0.videoId == cleanId }) {
                return exact
            }
        }
        guard !Task.isCancelled, !isLocalOnlyMode else { return nil }
        return Song(
            videoId: cleanId,
            title: cleanId,
            artist: "YouTube Music",
            sourceKind: .youtube
        )
    }

    /// Fetches a YouTube Music radio / autoplay queue seeded by `seed` using `RDAMVM` +
    /// `playlistPanelVideoWrapperRenderer` + `QueueBuilder.extend` (Android `Autoplay.takesVideos` parity).
    /// - Audio seeds ALWAYS prefer catalog audio tracks (`!isVideo`).
    /// - User-selected music video seeds (`seed.isVideo && !preferAudioOnly && !inParty`) continue with music videos.
    public func fetchRadioQueue(
        for seed: Song,
        existingQueue: [Song] = [],
        limit: Int = 25,
        preferAudioOnly: Bool = false,
        inParty: Bool = false
    ) async -> [Song] {
        guard !isLocalOnlyMode,
              seed.isYouTubeTrack || seed.sourceKind == .jiosaavn || seed.sourceKind == .addon || seed.sourceKind == .qobuz else {
            return []
        }
        let baseline = existingQueue.isEmpty ? [seed] : existingQueue
        let wantVideos = QueueBuilder.takesVideos(
            seed: seed,
            preferAudioOnly: preferAudioOnly,
            inParty: inParty
        )

        if let page = try? await innerTube.watchRadioQueue(seedVideoId: seed.videoId, preferAudio: !wantVideos),
           !page.songs.isEmpty {
            let extended = QueueBuilder.extend(
                existing: baseline,
                candidates: filterSongsIfNeeded(page.songs),
                limit: limit,
                preferVideos: wantVideos
            )
            if !extended.isEmpty {
                return extended
            }
        }

        // Fallback: YouTube Music Songs-filtered search, respecting audio vs video preference.
        let query = "\(seed.artist) \(seed.title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let searchHits = await search(query: query, scope: .youtube)
        return QueueBuilder.extend(
            existing: baseline,
            candidates: filterSongsIfNeeded(searchHits),
            limit: limit,
            preferVideos: wantVideos
        )
    }

    /// Resolves a YouTube Music playlist via `next` (`isAudioOnly: true`) so editorial video rows
    /// are paired directly with their catalog `MUSIC_VIDEO_TYPE_ATV` audio counterparts (Android `playlistAsAudio` parity).
    public func fetchPlaylistAsAudio(playlistId: String) async -> [Song] {
        guard let page = try? await innerTube.watchPlaylistAsAudio(playlistId: playlistId) else {
            return []
        }
        return filterSongsIfNeeded(page.songs)
    }

    // MARK: - Explicit Content Filtering

    private func filterSongsIfNeeded(_ songs: [Song]) -> [Song] {
        Self.filterExplicitSongs(songs, hideExplicit: hideExplicitContent)
    }

    private func filterShelvesIfNeeded(_ shelves: [BrowseShelf]) -> [BrowseShelf] {
        Self.filterExplicitShelves(shelves, hideExplicit: hideExplicitContent)
    }

    private func filterPageIfNeeded(_ page: BrowsePage) -> BrowsePage {
        Self.filterExplicitPage(page, hideExplicit: hideExplicitContent)
    }

    private func filterSearchResultsIfNeeded(_ results: OnlineSearchResults) -> OnlineSearchResults {
        Self.filterExplicitSearchResults(results, hideExplicit: hideExplicitContent)
    }

    public nonisolated static func filterExplicitSongs(_ songs: [Song], hideExplicit: Bool) -> [Song] {
        guard hideExplicit else { return songs }
        return songs.filter { !$0.isExplicit }
    }

    public nonisolated static func filterExplicitShelves(_ shelves: [BrowseShelf], hideExplicit: Bool) -> [BrowseShelf] {
        guard hideExplicit else { return shelves }
        return shelves.compactMap { shelf in
            let kept = shelf.items.filter { item in
                if case .song(let s) = item { return !s.isExplicit }
                return true
            }
            guard !kept.isEmpty else { return nil }
            return BrowseShelf(
                id: shelf.id,
                title: shelf.title,
                subtitle: shelf.subtitle,
                items: kept,
                layout: shelf.layout,
                subjectBrowseId: shelf.subjectBrowseId,
                moreBrowseId: shelf.moreBrowseId,
                moreParams: shelf.moreParams,
                isTopCard: shelf.isTopCard
            )
        }
    }

    public nonisolated static func filterExplicitPage(_ page: BrowsePage, hideExplicit: Bool) -> BrowsePage {
        guard hideExplicit else { return page }
        return BrowsePage(
            title: page.title,
            shelves: filterExplicitShelves(page.shelves, hideExplicit: true),
            continuationToken: page.continuationToken,
            headerThumbnailURL: page.headerThumbnailURL
        )
    }

    public nonisolated static func filterExplicitSearchResults(
        _ results: OnlineSearchResults,
        hideExplicit: Bool
    ) -> OnlineSearchResults {
        guard hideExplicit else { return results }
        let filteredTop: BrowseItem?
        if case .song(let s) = results.topResult, s.isExplicit {
            filteredTop = nil
        } else {
            filteredTop = results.topResult
        }
        return OnlineSearchResults(
            topResult: filteredTop,
            songs: results.songs.filter { !$0.isExplicit },
            artists: results.artists,
            albums: results.albums,
            playlists: results.playlists,
            more: results.more,
            continuationToken: results.continuationToken
        )
    }

    /// Background Qobuz / addon lookup used by Seamless Quality Upgrade mode while YouTube Opus audio is already playing.
    /// Prioritizes Qobuz (when signed in & enabled), then enabled add-ons for lossless output on audio tracks;
    /// skips user-selected music videos and parties.
    public func resolveAddonUpgrade(
        for song: Song,
        qualityTier: String = "LOSSLESS",
        inParty: Bool = false,
        preferAudioOnly: Bool = false
    ) async -> ResolvedStream? {
        let keepAsMusicVideo = song.isVideo && !preferAudioOnly
        guard !isLocalOnlyMode, song.sourceKind == .youtube, !inParty, !keepAsMusicVideo else { return nil }
        if qobuzEnabled && qobuz.isSignedIn && qobuz.canStream {
            let preferLossless = qualityTier != "LOW"
            if let qobuzStream = await qobuz.resolveDirectStream(
                for: song,
                qobuzEnabled: qobuzEnabled,
                preferLossless: preferLossless
            ) {
                return qobuzStream
            }
        }
        let activeAddons = addons.filter(\.enabled)
        guard !activeAddons.isEmpty else { return nil }
        return await resolveFromEnabledAddons(
            for: song,
            addons: activeAddons,
            qualityTier: qualityTier,
            timeoutSeconds: 20
        )
    }

    private func resolveFromEnabledAddons(
        for song: Song,
        addons activeAddons: [AddonConfig],
        qualityTier: String,
        timeoutSeconds: UInt64
    ) async -> ResolvedStream? {
        let target = TrackMatcher.Target(song: song)
        let workItems: [(AddonClient, String, String)] = activeAddons.map { config in
            (clientFor(config), config.name, config.preferredQuality ?? qualityTier)
        }

        return await withTaskGroup(of: ResolvedStream?.self) { group in
            group.addTask {
                for (client, name, tier) in workItems {
                    if Task.isCancelled { return nil }
                    if let resolved = await client.resolveDirectStream(for: target, addonName: name, tier: tier) {
                        return resolved
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    public func downloadTrack(
        _ song: Song,
        settings: AppSettings? = nil,
        playlistId: String? = nil,
        playlistTitle: String? = nil,
        trackNumber: Int? = nil,
        explicitAlbumArtist: String? = nil
    ) async throws {
        if isLocalOnlyMode || settings?.appMode == .localOnly {
            throw InnerTubeError.unplayable("Online downloads are disabled in Local Only mode.")
        }
        switch song.sourceKind {
        case .local, .download, .jellyfin, .webdav, .smb:
            throw InnerTubeError.unplayable("This track source cannot be downloaded from online catalogs.")
        case .youtube:
            guard song.isYouTubeTrack else {
                throw InnerTubeError.unplayable("This track source cannot be downloaded from online catalogs.")
            }
        case .jiosaavn, .addon, .qobuz:
            break
        }

        let wifiOnly = settings?.downloadWifiOnly ?? true
        let onCellularOrExpensive = NetworkPathMonitor.shared.isOnCellularOrExpensive
        if wifiOnly && onCellularOrExpensive {
            downloads.markBlockedByWifiOnly(song: song)
            throw InnerTubeError.unplayable("Waiting for Wi-Fi (Download over Wi-Fi only is enabled).")
        }

        let prepToken = downloads.markPreparing(song: song)

        let quality = settings?.downloadQuality ?? .high
        let stream: ResolvedStream
        do {
            var resolved: ResolvedStream
            if quality.keepsLossless {
                resolved = try await resolvePlayableStream(
                    for: song,
                    directSourceStream: true,
                    qualityTier: "LOSSLESS",
                    preferAudioOnly: true,
                    ignoreExistingDownload: true
                )
            } else if song.sourceKind == .jiosaavn || song.sourceKind == .addon || song.sourceKind == .qobuz {
                resolved = try await resolvePlayableStream(
                    for: song,
                    directSourceStream: false,
                    qualityTier: quality == .standard ? "LOW" : "HIGH",
                    preferAudioOnly: true,
                    ignoreExistingDownload: true
                )
            } else if quality == .high,
                      (settings?.directSourceStream ?? true),
                      (addons.contains(where: \.enabled) || (qobuzEnabled && qobuz.isSignedIn && qobuz.canStream)) {
                resolved = try await resolvePlayableStream(
                    for: song,
                    directSourceStream: true,
                    qualityTier: "HIGH",
                    preferAudioOnly: true,
                    ignoreExistingDownload: true
                )
            } else {
                resolved = try await resolveYouTubeFallback(
                    for: song,
                    includeVideo: false,
                    preferAudioOnly: true,
                    preferOpus: true,
                    maxKbps: quality.maxKbps
                )
            }

            if DownloadStore.isHLSPlaylist(mimeType: resolved.mimeType, url: resolved.url) {
                if song.sourceKind == .youtube {
                    resolved = try await resolveYouTubeMP4Fallback(
                        for: song,
                        includeVideo: false,
                        preferAudioOnly: true
                    )
                }
                if DownloadStore.isHLSPlaylist(mimeType: resolved.mimeType, url: resolved.url) {
                    throw InnerTubeError.unplayable(
                        "This stream is only available as an HLS playlist and cannot be downloaded directly."
                    )
                }
            }
            stream = resolved
        } catch is CancellationError {
            downloads.clearPreparing(videoId: song.videoId, token: prepToken)
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            downloads.clearPreparing(videoId: song.videoId, token: prepToken)
            throw CancellationError()
        } catch {
            downloads.markFailed(song: song, message: error.localizedDescription, preparingToken: prepToken)
            throw error
        }

        // If the user cancelled or started a newer retry while stream resolution was in flight, abort safely.
        guard downloads.isPreparingTokenValid(prepToken, for: song.videoId) else {
            return
        }

        let isPlaylist = playlistTitle != nil
        let template = isPlaylist
            ? (settings?.downloadPlaylistTemplate ?? DownloadPathTemplate.defaultPlaylistTemplate)
            : (settings?.downloadTemplate ?? DownloadPathTemplate.defaultTemplate)
        let options = DownloadRequestOptions(
            saveMode: settings?.downloadSaveMode ?? .documentsFiles,
            customFolderBookmarkData: settings?.downloadFolderBookmarkData,
            template: template,
            isPlaylist: isPlaylist,
            playlistTitle: playlistTitle,
            trackNumber: trackNumber,
            explicitAlbumArtist: explicitAlbumArtist,
            wifiOnly: wifiOnly,
            isCellularOrExpensive: onCellularOrExpensive
        )
        let refreshStream: (@Sendable () async throws -> ResolvedStream?)?
        if stream.sourceKind == .youtube {
            let maxKbps = quality.maxKbps
            refreshStream = { @MainActor [weak self] in
                guard let self else { return nil }
                var fresh = try await self.resolveYouTubeFallback(
                    for: song,
                    includeVideo: false,
                    preferAudioOnly: true,
                    preferOpus: true,
                    maxKbps: maxKbps,
                    bypassCache: true
                )
                if DownloadStore.isHLSPlaylist(mimeType: fresh.mimeType, url: fresh.url) {
                    fresh = try await self.resolveYouTubeMP4Fallback(
                        for: song,
                        includeVideo: false,
                        preferAudioOnly: true,
                        bypassCache: true
                    )
                }
                guard !DownloadStore.isHLSPlaylist(mimeType: fresh.mimeType, url: fresh.url) else {
                    return nil
                }
                return fresh
            }
        } else {
            refreshStream = nil
        }

        downloads.enqueueDownload(
            song: song,
            stream: stream,
            options: options,
            playlistId: playlistId,
            preparingToken: prepToken,
            refreshStream: refreshStream
        )
    }

    /// Downloads any missing tracks from a previously downloaded playlist when `syncDownloadedPlaylists` is ON.
    public func syncDownloadedPlaylistIfEnabled(
        playlistId: String,
        playlistTitle: String,
        songs: [Song],
        settings: AppSettings
    ) async {
        guard settings.syncDownloadedPlaylists,
              !isLocalOnlyMode,
              settings.appMode != .localOnly else { return }
        if settings.downloadWifiOnly && NetworkPathMonitor.shared.isOnCellularOrExpensive {
            return
        }
        let hasPlaylistDownloads = downloads.records.contains { $0.playlistId == playlistId }
        guard hasPlaylistDownloads else { return }
        for (index, song) in songs.enumerated() {
            if Task.isCancelled { break }
            if downloads.localSong(for: song.videoId) != nil { continue }
            if case .downloading = downloads.activeStates[song.videoId] { continue }
            try? await downloadTrack(
                song,
                settings: settings,
                playlistId: playlistId,
                playlistTitle: playlistTitle,
                trackNumber: index + 1
            )
        }
    }

    // MARK: - Add-on Management (Single, Bulk Import, Priority Reordering)

    /// Parses pasted multi-line bulk import text: trims whitespace, drops blank lines and `#` comments.
    public static func parseBulkAddonURLs(_ rawText: String) -> [String] {
        rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private static let sensitiveAddonQueryNames: Set<String> = [
        "token", "access_token", "apikey", "api_key", "key", "auth", "secret", "password", "pass",
    ]

    /// Validates that a normalized URL has an allowed http/https origin, rejects embedded userinfo
    /// and blocked metadata/link-local hosts, and strips sensitive auth query tokens before persistence.
    public static func validateAddonURL(_ rawURL: String) throws -> String {
        let normalized = AddonClient.normalizeBaseURL(rawURL)
        guard var components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              ModuleSandboxPolicy.classifyHost(host) != .alwaysBlocked else {
            throw AddonError.invalidBaseURL
        }
        if let items = components.queryItems {
            let filtered = items.filter { !sensitiveAddonQueryNames.contains($0.name.lowercased()) }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        guard let cleaned = components.string else {
            throw AddonError.invalidBaseURL
        }
        return AddonClient.normalizeBaseURL(cleaned)
    }

    /// Returns an existing installed add-on sharing the same normalized base URL (case-insensitive).
    public func duplicateAddon(forNormalizedURL normalized: String) -> AddonConfig? {
        addons.first { $0.baseURL.caseInsensitiveCompare(normalized) == .orderedSame }
    }

    /// Probes an add-on URL without modifying the installed list.
    /// Always assigns a local colon-free UUID as `AddonConfig.id` so untrusted manifests
    /// can never spoof or collide with another installed add-on's ID.
    public func testAddon(rawURL: String) async throws -> AddonConfig {
        let normalized = try Self.validateAddonURL(rawURL)
        let client = AddonClient(baseURL: normalized)
        let manifest = try await client.fetchManifest(forceRefresh: true)
        let localId = UUID().uuidString.replacingOccurrences(of: ":", with: "").lowercased()
        let displayName = (manifest.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? manifest.name!
            : (manifest.id.isEmpty ? (URL(string: normalized)?.host ?? "Add-on") : manifest.id)
        return AddonConfig(
            id: localId,
            name: displayName,
            baseURL: normalized,
            enabled: true
        )
    }

    public func testAndAddAddon(rawURL: String, replacingId: String? = nil) async throws -> AddonConfig {
        let config = try await testAddon(rawURL: rawURL)
        upsertAddon(config, replacingId: replacingId)
        return config
    }

    /// Inserts or updates a validated add-on config, keeping single write ownership & persistence.
    public func upsertAddon(
        _ config: AddonConfig,
        replacingId: String? = nil,
        preservePreferredQuality: Bool = true
    ) {
        var storedConfig = config
        if let replacingId, let idx = addons.firstIndex(where: { $0.id == replacingId }) {
            let preserveEnabled = addons[idx].enabled
            let preserveQuality = addons[idx].preferredQuality
            storedConfig.enabled = preserveEnabled
            if preservePreferredQuality {
                storedConfig.preferredQuality = storedConfig.preferredQuality ?? preserveQuality
            }
            addons[idx] = storedConfig
            addonClients.removeValue(forKey: replacingId)
        } else if let idx = addons.firstIndex(where: {
            $0.id == storedConfig.id || $0.baseURL.caseInsensitiveCompare(storedConfig.baseURL) == .orderedSame
        }) {
            addons[idx] = storedConfig
        } else {
            addons.append(storedConfig)
        }
        addonClients[storedConfig.id] = AddonClient(
            baseURL: storedConfig.baseURL,
            preferredQuality: storedConfig.preferredQuality
        )
    }

    /// Batch counterpart to single add-on install (exact Android `BulkSourceImportDialog` semantics):
    /// preserves pasted order, skips duplicate pasted or already-installed URLs, and never aborts on failure.
    public func bulkImportAddons(
        rawText: String,
        identifier: ((String) async throws -> AddonConfig)? = nil,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async -> BulkAddonImportResult {
        let entries = Self.parseBulkAddonURLs(rawText)
        guard entries.count <= Self.maxBulkImportURLs else {
            return BulkAddonImportResult(
                added: 0,
                skippedDuplicates: 0,
                failures: ["Please import no more than \(Self.maxBulkImportURLs) URLs at a time."]
            )
        }

        var added = 0
        var skipped = 0
        var failures: [String] = []
        var seenNormalized: Set<String> = []

        for (index, rawLine) in entries.enumerated() {
            onProgress?(index + 1, entries.count)

            let normalized: String
            do {
                normalized = try Self.validateAddonURL(rawLine)
            } catch {
                failures.append("Line \(index + 1): \(error.localizedDescription)")
                continue
            }

            let dedupeKey = normalized.lowercased()
            if !seenNormalized.insert(dedupeKey).inserted {
                skipped += 1
                continue
            }

            if duplicateAddon(forNormalizedURL: normalized) != nil {
                skipped += 1
                continue
            }

            do {
                let config: AddonConfig
                if let identifier {
                    config = try await identifier(normalized)
                } else {
                    config = try await testAddon(rawURL: normalized)
                }
                if duplicateAddon(forNormalizedURL: config.baseURL) != nil ||
                    addons.contains(where: { $0.id == config.id }) {
                    skipped += 1
                } else {
                    addons.append(config)
                    addonClients[config.id] = AddonClient(baseURL: config.baseURL, preferredQuality: config.preferredQuality)
                    added += 1
                }
            } catch {
                let reason = error.localizedDescription.isEmpty ? "Unrecognized source" : error.localizedDescription
                failures.append("Line \(index + 1): \(reason)")
            }
        }

        return BulkAddonImportResult(added: added, skippedDuplicates: skipped, failures: failures)
    }

    public func setAddonEnabled(id: String, enabled: Bool) {
        guard let idx = addons.firstIndex(where: { $0.id == id }) else { return }
        addons[idx].enabled = enabled
    }

    public func setAddonPreferredQuality(id: String, quality: String?) {
        guard let idx = addons.firstIndex(where: { $0.id == id }) else { return }
        addons[idx].preferredQuality = quality
        addonClients.removeValue(forKey: id)
    }

    public func moveAddon(fromIndex: Int, toIndex: Int) {
        guard fromIndex != toIndex,
              addons.indices.contains(fromIndex),
              addons.indices.contains(toIndex) else { return }
        let item = addons.remove(at: fromIndex)
        addons.insert(item, at: toIndex)
    }

    public func removeAddon(id: String) {
        addons.removeAll { $0.id == id }
        addonClients.removeValue(forKey: id)
    }

    private func clientFor(_ config: AddonConfig) -> AddonClient {
        if let existing = addonClients[config.id] { return existing }
        let client = AddonClient(baseURL: config.baseURL, preferredQuality: config.preferredQuality)
        addonClients[config.id] = client
        return client
    }

    private func persistAddons() {
        if let data = try? JSONEncoder().encode(addons) {
            defaults.set(data, forKey: Self.addonsKey)
        }
    }

    // MARK: - Online Playlist Management & Membership Index (Upstream v1.31.0 Parity)

    /// Returns user playlists currently loaded in the signed-in YouTube Music library (excluding Liked Music `VLLM`).
    public var userEditablePlaylists: [BrowseCollection] {
        guard let shelf = libraryShelves.first(where: { $0.id == "FEmusic_liked_playlists" }) else {
            return []
        }
        return shelf.items.compactMap { item -> BrowseCollection? in
            guard case .collection(let col) = item else { return nil }
            let id = col.browseId
            guard id != "VLLM", id != "VL_LM", id != "VLSE", !id.isEmpty else { return nil }
            return col
        }
    }

    /// Updates the local membership index whenever a playlist's track list is fetched.
    public func recordPlaylistMembership(playlistId: String, songs: [Song]) {
        let canonical = InnerTubeClient.canonicalPlaylistId(playlistId)
        playlistMembership.updateServerSnapshot(
            playlistId: canonical,
            videoIds: Set(songs.map(\.videoId))
        )
    }

    /// Adds one or more tracks to a YouTube Music playlist and records optimistic pending membership.
    public func addSongsToOnlinePlaylist(playlistId: String, songs: [Song]) async throws {
        let canonical = InnerTubeClient.canonicalPlaylistId(playlistId)
        let videoIds = songs.map(\.videoId).filter { !$0.isEmpty }
        guard !canonical.isEmpty, !videoIds.isEmpty else { return }
        try await innerTube.addSongsToPlaylist(playlistId: canonical, videoIds: videoIds)
        playlistMembership.recordMutation(playlistId: canonical, videoIds: videoIds, kind: .add)
    }

    /// Removes a track from a YouTube Music playlist and updates optimistic pending membership.
    public func removeSongFromOnlinePlaylist(playlistId: String, song: Song) async throws {
        let canonical = InnerTubeClient.canonicalPlaylistId(playlistId)
        guard !canonical.isEmpty, !song.videoId.isEmpty else { return }
        try await innerTube.removeSongFromPlaylist(
            playlistId: canonical,
            videoId: song.videoId,
            setVideoId: song.setVideoId
        )
        playlistMembership.recordMutation(playlistId: canonical, videoIds: [song.videoId], kind: .remove)
    }

    /// Renames a user-owned YouTube Music playlist and refreshes the Library shelves.
    public func renameOnlinePlaylist(playlistId: String, title: String, description: String? = nil) async throws {
        try await innerTube.renamePlaylist(playlistId: playlistId, title: title, description: description)
        await loadLibrary(force: true)
    }

    /// Deletes a user-owned YouTube Music playlist and refreshes the Library shelves.
    public func deleteOnlinePlaylist(playlistId: String) async throws {
        try await innerTube.deletePlaylist(playlistId: playlistId)
        await loadLibrary(force: true)
    }

    /// Uploads a custom square cover image to a user-owned YouTube Music playlist and refreshes Library.
    public func uploadOnlinePlaylistCover(playlistId: String, jpegData: Data) async throws {
        try await innerTube.uploadPlaylistCover(playlistId: playlistId, imageData: jpegData, mimeType: "image/jpeg")
        await loadLibrary(force: true)
    }

    /// Evicts transient stream, add-on, lyrics, mood-browse, Qobuz, and JS runtime caches under memory pressure.
    public func purgeMemoryCaches() async {
        moodCategoryCache.removeAll()
        artistDiscographyCache.removeAll()
        await streamResolver.clearCache()
        for client in addonClients.values {
            await client.clearCache()
        }
        await QobuzClient.shared.clearCaches()
        await LyricsService.shared.clearCache()
        await JavaScriptModuleRuntime.shared.purgeAll()
    }
}
