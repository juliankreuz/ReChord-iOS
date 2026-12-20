// ReChordNetwork — Offline background audio downloads manager & persisted download catalog.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore

public enum DownloadState: Sendable, Equatable {
    case idle
    case downloading(progress: Double)
    case completed(localURL: URL)
    case failed(String)
}

public struct DownloadedTrackRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { song.videoId }
    public let song: Song
    public let relativeFileName: String
    public let fileSizeBytes: Int64
    public let downloadedAt: Date
}

/// Manages offline audio downloads stored in `Application Support/ReChord/Downloads/`.
@MainActor
@Observable
public final class DownloadStore {
    public private(set) var records: [DownloadedTrackRecord] = []
    public private(set) var activeStates: [String: DownloadState] = [:]

    private let baseDirectory: URL
    private let indexURL: URL
    private var tasks: [String: Task<Void, Never>] = [:]

    public init(directory: URL? = nil) {
        let dir = directory ?? Self.defaultDownloadsDirectory()
        self.baseDirectory = dir
        self.indexURL = dir.appendingPathComponent("downloads-index.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        loadIndex()
    }

    public func localSong(for videoId: String) -> Song? {
        guard let record = records.first(where: { $0.song.videoId == videoId }) else { return nil }
        let fileURL = baseDirectory.appendingPathComponent(record.relativeFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return Song(
            videoId: record.song.videoId,
            title: record.song.title,
            artist: record.song.artist,
            thumbnailURL: record.song.thumbnailURL,
            durationSeconds: record.song.durationSeconds,
            albumName: record.song.albumName,
            localURL: fileURL,
            sourceKind: .download,
            codecName: record.song.codecName,
            sampleRateHz: record.song.sampleRateHz,
            bitDepth: record.song.bitDepth,
            bitrateKbps: record.song.bitrateKbps,
            dateAdded: record.downloadedAt
        )
    }

    public func allDownloadedSongs() -> [Song] {
        records.compactMap { localSong(for: $0.song.videoId) }
    }

    public var totalStorageBytes: Int64 {
        records.reduce(0) { $0 + $1.fileSizeBytes }
    }

    public func enqueueDownload(song: Song, stream: ResolvedStream) {
        let videoId = song.videoId
        tasks[videoId]?.cancel()
        activeStates[videoId] = .downloading(progress: 0.05)

        let ext = Self.fileExtension(for: stream.mimeType, fallbackCodec: stream.codecName)
        let safeId = videoId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let fileName = "\(safeId).\(ext)"
        let destination = baseDirectory.appendingPathComponent(fileName)

        tasks[videoId] = Task { [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: stream.url)
                for (k, v) in stream.headers {
                    request.setValue(v, forHTTPHeaderField: k)
                }
                let (tempURL, response) = try await URLSession.shared.download(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    self.activeStates[videoId] = .failed("HTTP \(http.statusCode)")
                    return
                }
                if FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: tempURL, to: destination)
                let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

                let record = DownloadedTrackRecord(
                    song: song,
                    relativeFileName: fileName,
                    fileSizeBytes: size,
                    downloadedAt: Date()
                )
                self.records.removeAll { $0.song.videoId == videoId }
                self.records.insert(record, at: 0)
                self.saveIndex()
                self.activeStates[videoId] = .completed(localURL: destination)
            } catch {
                self.activeStates[videoId] = .failed(error.localizedDescription)
            }
        }
    }

    public func deleteDownload(videoId: String) {
        tasks[videoId]?.cancel()
        tasks[videoId] = nil
        if let record = records.first(where: { $0.song.videoId == videoId }) {
            let fileURL = baseDirectory.appendingPathComponent(record.relativeFileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        records.removeAll { $0.song.videoId == videoId }
        activeStates.removeValue(forKey: videoId)
        saveIndex()
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([DownloadedTrackRecord].self, from: data) else {
            return
        }
        records = decoded.filter {
            FileManager.default.fileExists(atPath: baseDirectory.appendingPathComponent($0.relativeFileName).path)
        }
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private static func defaultDownloadsDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("ReChord/Downloads", isDirectory: true)
    }

    private static func fileExtension(for mimeType: String, fallbackCodec: String) -> String {
        let lower = mimeType.lowercased()
        if lower.contains("flac") { return "flac" }
        if lower.contains("mp4") || lower.contains("aac") { return "m4a" }
        if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
        if lower.contains("wav") { return "wav" }
        if lower.contains("webm") || lower.contains("opus") { return "webm" }
        return fallbackCodec.lowercased() == "flac" ? "flac" : "m4a"
    }
}
