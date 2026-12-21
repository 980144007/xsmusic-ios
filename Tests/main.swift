import Foundation

let lines = LyricLine.parse("""
[ar:测试]
[offset:-500]
[00:02.25][01:00.010] 多时间戳
[00:00.10] 起点
[00:03] 第三句
[00:04.00] 
""")
precondition(lines.map(\.text) == ["起点", "多时间戳", "第三句", "多时间戳"])
let expectedTimes = [0.0, 1.75, 2.5, 59.51]
for (line, time) in zip(lines, expectedTimes) { precondition(abs(line.time - time) < 0.0001) }
precondition(LyricLine.currentIndex(in: [], at: 10) == nil)
precondition(LyricLine.currentIndex(in: lines, at: -1) == nil)
precondition(LyricLine.currentIndex(in: lines, at: 1.75) == 1)
precondition(LyricLine.currentIndex(in: lines, at: 60) == 3)
precondition(LyricLine.parse("[ar:Artist]\n[00:99]Invalid").isEmpty)

let track = Track(title: "测试歌曲", source: .file("track.mp3"), lyrics: lines)
let playlist = Playlist(name: "测试歌单", trackIDs: [track.id])
let library = Library(tracks: [track], favorites: [track.id], playlists: [playlist])
let loaded = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
precondition(loaded.tracks == [track])
precondition(loaded.favorites == [track.id])
precondition(loaded.playlists.first?.id == playlist.id)
precondition(loaded.playlists.first?.trackIDs == [track.id])
print("Library and LRC checks passed.")
