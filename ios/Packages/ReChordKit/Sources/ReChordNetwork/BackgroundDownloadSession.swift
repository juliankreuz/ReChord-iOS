// ReChordNetwork — Delegate-driven URLSession background download coordinator for iOS offline tracks.
// Uses `URLSessionConfiguration.background` inside real iOS app bundles (with persisted pending manifest
// and live `didWriteData` progress), and falls back safely to ephemeral delegate sessions in SwiftPM/CLI tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import OSLog
import Synchronization

/// Persisted record for an in-flight background download so app relaunches can audit or clean up pending tasks.
public struct PendingBackgroundDownload: Codable, Sendable, Equatable {
    public let videoId: String
    public let taskIdentifier: Int
    public let startedAt: Date

    public init(videoId: String, taskIdentifier: Int, startedAt: Date = Date()) {
        self.videoId = videoId
        self.taskIdentifier = taskIdentifier
        self.startedAt = startedAt
    }
}

/// Delegate-based download session supporting iOS background transfer continuation and real-time byte progress.
/// Never uses `URLSession.download(for:)` on a background configuration (which throws `NSGenericException` on iOS).
public final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public static let sessionIdentifier = "com.rechord.ios.downloads"
    public static let shared = BackgroundDownloadSession()

    private static let logger = Logger(subsystem: "com.rechord.app", category: "BackgroundDownloadSession")

    private struct ActiveTaskEntry: Sendable {
        let videoId: String
        let continuation: CheckedContinuation<(URL, URLResponse), Error>
        let onProgress: (@Sendable (Double) -> Void)?
        var movedTempURL: URL?
        var moveError: Error?
    }

    private struct CoordinatorState: Sendable {
        var entries: [Int: ActiveTaskEntry] = [:]
        var activeTasks: [Int: URLSessionDownloadTask] = [:]
        var earlyCancelledTaskIds: Set<Int> = []
        var backgroundCompletionHandler: (@Sendable () -> Void)?
        var pendingRecords: [Int: PendingBackgroundDownload] = [:]
    }

    private let state = Mutex(CoordinatorState())
    private let sessionIdentifier: String
    private let stagingDirectory: URL
    private let manifestURL: URL
    private let delegateQueue: OperationQueue
    private let manifestQueue = DispatchQueue(label: "com.rechord.downloads.manifest", qos: .utility)
    private var sessionStorage: URLSession!

    /// True when running with a genuine iOS `URLSessionConfiguration.background` session.
    public let isUsingBackgroundConfiguration: Bool

    public init(
        identifier: String = BackgroundDownloadSession.sessionIdentifier,
        forceEphemeral: Bool = false,
        stagingDirectory: URL? = nil,
        protocolClasses: [AnyClass]? = nil
    ) {
        self.sessionIdentifier = identifier
        let queue = OperationQueue()
        queue.name = "com.rechord.downloads.delegate"
        queue.maxConcurrentOperationCount = 1
        self.delegateQueue = queue

        let rootDir: URL
        if let stagingDirectory {
            rootDir = stagingDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            rootDir = caches.appendingPathComponent("ReChordBackgroundDownloads", isDirectory: true)
        }
        self.stagingDirectory = rootDir
        self.manifestURL = rootDir.appendingPathComponent("pending-downloads.json")

        let useBackground: Bool
        #if os(iOS)
        let bundleId = Bundle.main.bundleIdentifier ?? ""
        useBackground = !forceEphemeral && !bundleId.isEmpty && !bundleId.contains("xctest")
        #else
        useBackground = false
        #endif
        self.isUsingBackgroundConfiguration = useBackground

        super.init()

        let config: URLSessionConfiguration
        #if os(iOS)
        if useBackground {
            config = URLSessionConfiguration.background(withIdentifier: identifier)
            config.isDiscretionary = false
            config.sessionSendsLaunchEvents = true
            config.waitsForConnectivity = true
        } else {
            config = URLSessionConfiguration.ephemeral
            config.waitsForConnectivity = false
            if let protocolClasses {
                config.protocolClasses = protocolClasses
            }
        }
        #else
        config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        #endif
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil

        self.sessionStorage = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        loadPendingManifest()
    }

    /// Starts a delegate-driven download task and awaits its completion with live progress callbacks.
    public func download(
        request: URLRequest,
        videoId: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (URL, URLResponse) {
        try Task.checkCancellation()
        let task = sessionStorage.downloadTask(with: request)
        let taskId = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldCancelImmediately = state.withLock { s -> Bool in
                    if s.earlyCancelledTaskIds.remove(taskId) != nil || Task.isCancelled {
                        return true
                    }
                    s.entries[taskId] = ActiveTaskEntry(
                        videoId: videoId,
                        continuation: continuation,
                        onProgress: onProgress
                    )
                    s.activeTasks[taskId] = task
                    s.pendingRecords[taskId] = PendingBackgroundDownload(videoId: videoId, taskIdentifier: taskId)
                    return false
                }
                if shouldCancelImmediately {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                persistPendingManifest()
                task.resume()
            }
        } onCancel: {
            let taskToCancel = self.state.withLock { s -> URLSessionDownloadTask? in
                if let active = s.activeTasks[taskId] {
                    return active
                }
                s.earlyCancelledTaskIds.insert(taskId)
                return nil
            }
            taskToCancel?.cancel()
        }
    }

    /// Cancels all tasks and invalidates the underlying `URLSession` (for test teardown).
    public func invalidateAndCancel() {
        sessionStorage.invalidateAndCancel()
    }

    /// Registers the system background completion handler delivered by UIKit's `AppDelegate`.
    public func handleEventsForBackgroundURLSession(
        identifier: String,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        guard identifier == sessionIdentifier else {
            completionHandler()
            return
        }
        let previous = state.withLock { s -> (@Sendable () -> Void)? in
            let old = s.backgroundCompletionHandler
            s.backgroundCompletionHandler = completionHandler
            return old
        }
        if let previous {
            DispatchQueue.main.async {
                previous()
            }
        }
    }

    /// Snapshot of currently pending background downloads (used for diagnostics and tests).
    public func pendingDownloadsSnapshot() -> [PendingBackgroundDownload] {
        state.withLock { Array($0.pendingRecords.values) }
    }

    // MARK: - URLSessionDownloadDelegate

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        let callback = state.withLock { $0.entries[downloadTask.taskIdentifier]?.onProgress }
        callback?(ratio)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Apple deletes `location` immediately after this delegate method returns,
        // so move/copy into our staging directory synchronously before returning.
        let fm = FileManager.default
        let staged = stagingDirectory.appendingPathComponent("bg-\(UUID().uuidString).tmp")
        var movedURL: URL?
        var moveErr: Error?
        do {
            try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            do {
                try fm.moveItem(at: location, to: staged)
            } catch {
                try fm.copyItem(at: location, to: staged)
            }
            movedURL = staged
        } catch {
            moveErr = error
            Self.logger.error("Failed to preserve downloaded temp file: \(error.localizedDescription, privacy: .public)")
        }

        state.withLock { s in
            if var entry = s.entries[downloadTask.taskIdentifier] {
                entry.movedTempURL = movedURL
                entry.moveError = moveErr
                s.entries[downloadTask.taskIdentifier] = entry
            } else if let movedURL {
                // Orphaned relaunch completion without an active caller: clean up temp file.
                try? fm.removeItem(at: movedURL)
            }
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let taskId = task.taskIdentifier
        let entry = state.withLock { s -> ActiveTaskEntry? in
            s.activeTasks.removeValue(forKey: taskId)
            s.pendingRecords.removeValue(forKey: taskId)
            return s.entries.removeValue(forKey: taskId)
        }
        persistPendingManifest()

        guard let entry else { return }

        if let error {
            if let moved = entry.movedTempURL {
                try? FileManager.default.removeItem(at: moved)
            }
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                entry.continuation.resume(throwing: CancellationError())
            } else {
                entry.continuation.resume(throwing: error)
            }
            return
        }

        if let moveErr = entry.moveError {
            entry.continuation.resume(throwing: moveErr)
            return
        }

        guard let fileURL = entry.movedTempURL, let response = task.response else {
            if let moved = entry.movedTempURL {
                try? FileManager.default.removeItem(at: moved)
            }
            entry.continuation.resume(throwing: URLError(.cannotOpenFile))
            return
        }
        entry.continuation.resume(returning: (fileURL, response))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = state.withLock { s -> (@Sendable () -> Void)? in
            let current = s.backgroundCompletionHandler
            s.backgroundCompletionHandler = nil
            return current
        }
        guard let handler else { return }
        DispatchQueue.main.async {
            handler()
        }
    }

    // MARK: - Pending Manifest Persistence

    private func loadPendingManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([PendingBackgroundDownload].self, from: data) else {
            return
        }
        state.withLock { s in
            for item in decoded {
                s.pendingRecords[item.taskIdentifier] = item
            }
        }
    }

    private func persistPendingManifest() {
        manifestQueue.async { [weak self] in
            guard let self else { return }
            let records = self.state.withLock { Array($0.pendingRecords.values) }
            let url = self.manifestURL
            let dir = self.stagingDirectory
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(records)
                try data.write(to: url, options: .atomic)
            } catch {
                Self.logger.debug("Unable to persist pending download manifest: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
