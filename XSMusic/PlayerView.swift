import SwiftUI

@MainActor
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: Playback
    @ObservedObject var store: LibraryStore
    @State private var scrubTime: Double?
    @State private var showingQueue = false
    @State private var errorMessage: String?

    private var track: Track? {
        guard let entry = playback.current else { return nil }
        return store.library.tracks.first { $0.id == entry.id } ?? entry.track
    }

    var body: some View {
        NavigationStack {
            if let track {
                VStack(spacing: 14) {
                    Text(track.title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(2)
                    lyricPane(track.lyrics).id(track.id)
                    timeline
                    transport(track)
                }
                .padding(20)
                .frame(maxWidth: 550)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RadialGradient(colors: [Color(red: 0.24, green: 0.16, blue: 0.06), .black], center: .top,
                                   startRadius: 5, endRadius: 520).ignoresSafeArea()
                }
                .navigationTitle("正在播放")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Button { showingQueue = true } label: {
                            Image(systemName: "list.bullet").accessibilityLabel("播放队列")
                        }
                    }
                }
            } else {
                ContentUnavailableView("播放队列为空", systemImage: "music.note")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            }
        }
        .onChange(of: track?.id) { _, _ in scrubTime = nil }
        .sheet(isPresented: $showingQueue) {
            NavigationStack {
                List(playback.queue) { entry in
                    Button {
                        if playback.current?.id != entry.id,
                           let target = playback.queue.firstIndex(where: { $0.id == entry.id }) { playback.select(target) }
                        showingQueue = false
                    } label: {
                        Label(entry.track.title, systemImage: playback.current?.id == entry.id ? "waveform" : "music.note")
                    }
                }
                .navigationTitle("播放队列")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingQueue = false } } }
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { !showingQueue && (errorMessage != nil || playback.errorMessage != nil) },
                                                  set: { if !$0 { errorMessage = nil; playback.errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? playback.errorMessage ?? "") }
    }

    @ViewBuilder
    private func lyricPane(_ lines: [LyricLine]) -> some View {
        if lines.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "opticaldisc").font(.system(size: 64)).foregroundStyle(Color.accentColor)
                Text("暂无歌词").font(.headline)
                Text("可在曲库长按歌曲导入 LRC 文件").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxHeight: .infinity)
        } else {
            let active = LyricLine.currentIndex(in: lines, at: scrubTime ?? playback.position)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 18) {
                        ForEach(lines.indices, id: \.self) { index in
                            Button { playback.seek(to: lines[index].time) } label: {
                                Text(lines[index].text)
                                    .font(index == active ? .headline : .body)
                                    .foregroundStyle(index == active ? Color.accentColor : Color.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(.vertical, 16)
                }
                .onChange(of: active, initial: true) { oldValue, newValue in
                    if oldValue == newValue { reader.scrollTo(newValue ?? 0, anchor: .center) }
                    else { withAnimation(.easeInOut(duration: 0.22)) { reader.scrollTo(newValue ?? 0, anchor: .center) } }
                }
            }
        }
    }

    private var timeline: some View {
        let upper = max(playback.duration, 1)
        return VStack(spacing: 4) {
            Slider(value: Binding(get: { min(scrubTime ?? playback.position, upper) }, set: { scrubTime = $0 }),
                   in: 0...upper, onEditingChanged: { editing in
                if !editing, let scrubTime {
                    playback.seek(to: scrubTime)
                    self.scrubTime = nil
                }
            })
            .disabled(playback.duration <= 0)
            .accessibilityLabel("播放进度")
            HStack {
                Text(timeLabel(scrubTime ?? playback.position))
                Spacer()
                Text(playback.duration > 0 ? timeLabel(playback.duration) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func transport(_ track: Track) -> some View {
        let favorite = store.library.favorites.contains(track.id)
        return HStack(spacing: 14) {
            control("backward.end.fill", "上一首", action: playback.previous)
            control(playback.isPlaying ? "pause.circle.fill" : "play.circle.fill",
                    playback.isPlaying ? "暂停" : "播放", size: 58, action: playback.toggle)
            control("forward.end.fill", "下一首", action: playback.next).disabled(!playback.hasNext)
            control(favorite ? "heart.fill" : "heart", favorite ? "取消收藏" : "收藏") {
                do { try store.toggleFavorite(track) }
                catch { errorMessage = error.localizedDescription }
            }
        }
    }

    private func control(_ symbol: String, _ label: String, size: CGFloat = 20, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(label)
        }
        .buttonStyle(.borderless)
    }

    private func timeLabel(_ seconds: Double) -> String {
        let whole = Int(min(max(seconds, 0), Double(Int32.max)))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
