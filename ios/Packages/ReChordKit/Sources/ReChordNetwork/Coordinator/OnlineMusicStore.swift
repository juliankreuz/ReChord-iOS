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

    public internal(set) var homeShelves: [BrowseShelf] = []
    public internal(set) var recentsShelf: BrowseShelf?
    public internal(set) var exploreShelves: [BrowseShelf] = []
    public internal(set) var moodGenreSections: [MoodGenreSection] = []
    public internal(set) var topPicks: [TopPick] = []
    public internal(set) var homeContinuationToken: String?
    public internal(set) var isLoadingHome: Bool = false
    public internal(set) var isLoadingMoreHome: Bool = false
    public internal(set) var isLoadingExplore: Bool = false
    public internal(set) var isSignedInToYouTube: Bool = false
    public internal(set) var currentAccount: YouTubeAccountInfo?
    public internal(set) var googleAccounts: [GoogleAccountSession] = []
    public internal(set) var activeAccountId: String?
    public internal(set) var activeProfileId: String?
    public internal(set) var isLoadingChannels: Bool = false
    public internal(set) var authRevision: Int = 0
    public internal(set) var lastHomeError: String?
    public internal(set) var sessionExpiredNotice: String?
    public internal(set) var libraryShelves: [BrowseShelf] = []
    public internal(set) var youtubeLikedSongs: [Song] = []
    public internal(set) var youtubeLikedSongIds: Set<String> = []
    public internal(set) var librarySongs: [Song] = []
    public internal(set) var likedContinuationToken: String?
    var seenLikedContinuationTokens: Set<String> = []
    public internal(set) var isLoadingMoreLikedSongs: Bool = false
    public internal(set) var isLoadingLibrary: Bool = false
    public internal(set) var libraryError: String?
    public internal(set) var playlistMembership = PlaylistMembershipIndex()
    /// Cached per-playlist ownership (`canonicalPlaylistId -> isOwned`) populated on playlist browse/creation.
    public internal(set) var playlistOwnershipCache: [String: Bool] = [:]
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

    let defaults: UserDefaults
    let keychain: KeychainStore
    var addonClients: [String: AddonClient] = [:]
    var homeLoadGeneration: Int = 0
    var exploreLoadGeneration: Int = 0
    var libraryLoadGeneration: Int = 0
    var accountLoadGeneration: Int = 0
    var profileSwitchTask: Task<Void, Never>?
    var moodCategoryCache: [String: [BrowseShelf]] = [:]
    var artistDiscographyCache: [String: [Song]] = [:]
    static let maxArtistDiscographyCache = 16
    var hasHydratedSavedSessions: Bool = false
    var savedSessionsHydrationTask: Task<Void, Never>?
    var hasModifiedSavedSessionsBeforeHydration: Bool = false
    static let addonsKey = "rechord.network.addons"
    static let savedSessionsKeychainAccount = "rechord.ytm.savedSessions.v1"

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

    func resetFeedCachesForAuthChange() {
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
}
