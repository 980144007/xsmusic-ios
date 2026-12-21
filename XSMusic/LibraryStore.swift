import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var library = Library()
    private var directory: URL?
    private(set) var loadError: String?

    init() {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let folder = base.appendingPathComponent("XSMusic", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let index = folder.appendingPathComponent("library.json")
            if FileManager.default.fileExists(atPath: index.path) {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: index))
            }
            directory = folder
        } catch {
            loadError = "无法读取本地曲库：\(error.localizedDescription)"
        }
    }

    func url(for track: Track) -> URL? {
        switch track.source {
        case let .file(name): return directory?.appendingPathComponent(name)
        case let .stream(url): return url
        }
    }

    func importAudio(_ urls: [URL]) async -> [String] {
        guard let directory else { return [loadError ?? "无法打开本地曲库。"] }
        var errors: [String] = []
        for url in urls {
            let fullName = UUID().uuidString + (url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)")
            let target = directory.appendingPathComponent(fullName)
            do {
                try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: url, to: target)
                }.value
                try update { $0.tracks.append(Track(title: url.deletingPathExtension().lastPathComponent,
                                                     source: .file(fullName))) }
            } catch {
                try? FileManager.default.removeItem(at: target)
                errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return errors
    }

    func addStream(address: String, title: String) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              let url = parts.url else { throw LibraryError.invalidURL }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = url.deletingPathExtension().lastPathComponent
        try update { library in
            guard !library.tracks.contains(where: { $0.source == .stream(url) }) else { throw LibraryError.duplicate }
            library.tracks.append(Track(title: name.isEmpty ? (fallback.isEmpty ? host : fallback) : name,
                                        source: .stream(url)))
        }
    }

    func importLyrics(_ url: URL, trackID: UUID) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? ""
        let lyrics = LyricLine.parse(text)
        guard !lyrics.isEmpty else { throw LibraryError.invalidLyrics }
        try update { library in
            guard let index = library.tracks.firstIndex(where: { $0.id == trackID }) else { throw LibraryError.staleTrack }
            library.tracks[index].lyrics = lyrics
        }
    }

    func toggleFavorite(_ track: Track) throws {
        try update {
            if !$0.favorites.insert(track.id).inserted { $0.favorites.remove(track.id) }
        }
    }

    func createPlaylist(_ name: String) throws -> UUID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(name.count),
              !library.playlists.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { throw LibraryError.invalidPlaylist }
        let playlist = Playlist(name: name)
        try update { $0.playlists.append(playlist) }
        return playlist.id
    }

    func setMembership(_ isMember: Bool, trackID: UUID, playlistID: UUID) throws {
        try update { library in
            guard let index = library.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
            if isMember {
                if !library.playlists[index].trackIDs.contains(trackID) { library.playlists[index].trackIDs.append(trackID) }
            } else {
                library.playlists[index].trackIDs.removeAll { $0 == trackID }
            }
        }
    }

    func deletePlaylist(_ id: UUID) throws {
        try update { $0.playlists.removeAll { $0.id == id } }
    }

    func deleteTrack(_ track: Track) throws {
        try update { library in
            library.tracks.removeAll { $0.id == track.id }
            library.favorites.remove(track.id)
            for index in library.playlists.indices { library.playlists[index].trackIDs.removeAll { $0 == track.id } }
        }
        if case .file = track.source, let url = url(for: track) { try? FileManager.default.removeItem(at: url) }
    }

    private func update(_ mutate: (inout Library) throws -> Void) throws {
        guard let directory else { throw CocoaError(.fileWriteUnknown) }
        var copy = library
        try mutate(&copy)
        try JSONEncoder().encode(copy).write(to: directory.appendingPathComponent("library.json"), options: .atomic)
        library = copy
    }
}
