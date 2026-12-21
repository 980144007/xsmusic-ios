import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
struct XSMusicApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var playback = Playback()

    var body: some Scene {
        WindowGroup {
            LibraryView(store: store, playback: playback)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.96, green: 0.77, blue: 0.38))
        }
    }
}

@MainActor
private struct LibraryView: View {
    enum Filter: Equatable { case all, favorites, playlist(UUID) }
    enum Sheet: String, Identifiable { case player, playlist, stream; var id: String { rawValue } }

    @ObservedObject var store: LibraryStore
    @ObservedObject var playback: Playback
    @State private var filter = Filter.all
    @State private var sheet: Sheet?
    @State private var query = ""
    @State private var importing = false
    @State private var copying = false
    @State private var lyricsTarget: UUID?
    @State private var trackToDelete: Track?
    @State private var deletingPlaylist = false
    @State private var errorMessage: String?

    private var playlist: Playlist? {
        guard case let .playlist(id) = filter else { return nil }
        return store.library.playlists.first { $0.id == id }
    }

    private var tracks: [Track] {
        let all = store.library.tracks
        let collection: [Track]
        switch filter {
        case .all: collection = all
        case .favorites: collection = all.filter { store.library.favorites.contains($0.id) }
        case .playlist:
            let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
            collection = playlist?.trackIDs.compactMap { byID[$0] } ?? []
        }
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return keyword.isEmpty ? collection : collection.filter { $0.title.localizedStandardContains(keyword) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let loadError = store.loadError { Text(loadError).foregroundStyle(.secondary) }
                collectionHeader
                if copying { ProgressView("正在导入音频…") }
                if tracks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(query.isEmpty ? "还没有歌曲" : "没有匹配的歌曲").font(.headline)
                        Text(filter == .all ? "通过右上角的 + 导入音频或添加链接。" : "在曲库长按歌曲即可收藏或加入歌单。")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                }
                ForEach(tracks) { track in
                    Button { start([track]) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: playback.current?.id == track.id ? "waveform" : "music.note")
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)
                            Text(track.title).foregroundStyle(.primary)
                            Spacer()
                            if store.library.favorites.contains(track.id) {
                                Image(systemName: "heart.fill").font(.caption).foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { trackMenu(track) }
                }
            }
            .searchable(text: $query, prompt: "搜索当前曲库或歌单")
            .navigationTitle("香帅音乐")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { openImporter(for: nil) } label: { Label("导入音频文件", systemImage: "folder") }
                        Button { sheet = .stream } label: { Label("添加音频直链", systemImage: "link") }
                        Button { sheet = .playlist } label: { Label("新建歌单", systemImage: "music.note.list") }
                    } label: { Image(systemName: "plus").accessibilityLabel("添加") }
                    .disabled(copying || store.loadError != nil)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if let current = playback.current { miniPlayer(current) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: lyricsTarget == nil ? [.audio] : [.item],
                      allowsMultipleSelection: lyricsTarget == nil, onCompletion: importFiles)
        .sheet(item: $sheet) { value in
            switch value {
            case .player: PlayerView(playback: playback, store: store)
            case .playlist:
                EntryView(title: "新建歌单", namePrompt: "歌单名称", needsAddress: false) { name, _ in
                    filter = .playlist(try store.createPlaylist(name))
                    query = ""
                }
            case .stream:
                EntryView(title: "添加音频直链", namePrompt: "歌曲名称（可选）", needsAddress: true) { name, address in
                    try store.addStream(address: address, title: name)
                    filter = .all
                    query = ""
                }
            }
        }
        .alert("操作未完成", isPresented: Binding(get: {
            sheet == nil && (errorMessage != nil || playback.errorMessage != nil)
        }, set: { visible in
            if !visible { errorMessage = nil; playback.errorMessage = nil }
        })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? playback.errorMessage ?? "") }
        .confirmationDialog("从曲库移除歌曲？", isPresented: Binding(get: { trackToDelete != nil }, set: { visible in
            if !visible { trackToDelete = nil }
        }), titleVisibility: .visible, presenting: trackToDelete) { track in
            Button("移除歌曲", role: .destructive) {
                perform {
                    try store.deleteTrack(track)
                    playback.remove(track.id)
                }
            }
        } message: { _ in Text("歌曲也会从收藏和歌单中移除。原始导入文件不受影响。") }
        .confirmationDialog("删除歌单？", isPresented: $deletingPlaylist, titleVisibility: .visible, presenting: playlist) { playlist in
            Button("删除歌单", role: .destructive) {
                perform {
                    try store.deletePlaylist(playlist.id)
                    filter = .all
                }
            }
        } message: { _ in Text("删除歌单不会删除歌曲。") }
    }

    private var collectionHeader: some View {
        HStack {
            Menu {
                Button("全部歌曲") { filter = .all }
                Button("我的收藏") { filter = .favorites }
                ForEach(store.library.playlists) { entry in Button(entry.name) { filter = .playlist(entry.id) } }
                if playlist != nil {
                    Divider()
                    Button("删除当前歌单", role: .destructive) { deletingPlaylist = true }
                }
            } label: {
                Label(playlist?.name ?? (filter == .favorites ? "我的收藏" : "全部歌曲"), systemImage: "chevron.down")
            }
            Spacer()
            Button { start(tracks) } label: { Label("播放全部", systemImage: "play.fill") }
                .disabled(tracks.isEmpty)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func trackMenu(_ track: Track) -> some View {
        let favorite = store.library.favorites.contains(track.id)
        Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "heart.slash" : "heart") {
            perform { try store.toggleFavorite(track) }
        }
        if !store.library.playlists.isEmpty {
            Menu("歌单", systemImage: "music.note.list") {
                ForEach(store.library.playlists) { entry in
                    let member = entry.trackIDs.contains(track.id)
                    Button("\(member ? "移出" : "加入")「\(entry.name)」") {
                        perform { try store.setMembership(!member, trackID: track.id, playlistID: entry.id) }
                    }
                }
            }
        }
        Button("导入 LRC 歌词", systemImage: "text.quote") { openImporter(for: track.id) }
        Button("从曲库移除", systemImage: "trash", role: .destructive) { trackToDelete = track }
    }

    private func miniPlayer(_ entry: Playback.Entry) -> some View {
        HStack {
            Button { sheet = .player } label: {
                HStack(spacing: 12) {
                    Image(systemName: "music.note.house.fill").font(.title2).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.track.title).lineLimit(1).foregroundStyle(.primary)
                        Text("正在播放").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { playback.toggle() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(playback.isPlaying ? "暂停" : "播放")
            }
            Button { playback.next() } label: {
                Image(systemName: "forward.end.fill").frame(width: 44, height: 44).accessibilityLabel("下一首")
            }
            .disabled(!playback.hasNext)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private func start(_ tracks: [Track]) {
        let entries = tracks.compactMap { track in store.url(for: track).map { Playback.Entry(track: track, url: $0) } }
        if let first = entries.first { playback.start(entries, at: first.id) }
    }

    private func openImporter(for trackID: UUID?) {
        guard !copying else { return }
        lyricsTarget = trackID
        importing = true
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        let target = lyricsTarget
        lyricsTarget = nil
        switch result {
        case let .success(urls):
            if let target, let url = urls.first { perform { try store.importLyrics(url, trackID: target) } }
            else if !urls.isEmpty {
                copying = true
                Task { @MainActor in
                    let errors = await store.importAudio(urls)
                    copying = false
                    filter = .all
                    query = ""
                    if !errors.isEmpty { errorMessage = errors.joined(separator: "\n") }
                }
            }
        case let .failure(error): errorMessage = error.localizedDescription
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { errorMessage = error.localizedDescription }
    }
}

@MainActor
private struct EntryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var message: String?
    let title: String
    let namePrompt: String
    let needsAddress: Bool
    let save: (String, String) throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField(namePrompt, text: $name)
                if needsAddress {
                    TextField("https://…", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("填写有权播放的音频直链，链接不是歌单或歌曲网页。")
                        .foregroundStyle(.secondary)
                }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do { try save(name, address); dismiss() }
                        catch { message = error.localizedDescription }
                    }
                }
            }
        }
    }
}
