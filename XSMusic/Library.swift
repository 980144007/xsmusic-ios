import Foundation

struct Track: Codable, Identifiable, Equatable {
    enum Source: Codable, Equatable {
        case file(String)
        case stream(URL)
    }

    var id = UUID()
    let title: String
    let source: Source
    var lyrics: [LyricLine] = []
}

struct LyricLine: Codable, Equatable {
    let time: TimeInterval
    let text: String

    private static let timestamp = try! NSRegularExpression(pattern: #"\[(\d+):([0-5]?\d)(?:[.:](\d{1,3}))?\]"#)
    private static let offset = try! NSRegularExpression(pattern: #"\[offset:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive)

    static func parse(_ source: String) -> [LyricLine] {
        let offsetValue = offset.firstMatch(in: source, range: NSRange(source.startIndex..., in: source))
            .flatMap { Range($0.range(at: 1), in: source) }
            .flatMap { Double(source[$0]) } ?? 0

        let lines = source.split(whereSeparator: \.isNewline).flatMap { part -> [LyricLine] in
            let line = String(part)
            let matches = timestamp.matches(in: line, range: NSRange(line.startIndex..., in: line))
            guard let lastMatch = matches.last, let lastRange = Range(lastMatch.range, in: line) else { return [] }
            let text = line[lastRange.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return [] }

            return matches.compactMap { match in
                func digits(_ group: Int) -> Substring? {
                    Range(match.range(at: group), in: line).map { line[$0] }
                }
                guard let minutes = digits(1).flatMap({ Double($0) }),
                      let seconds = digits(2).flatMap({ Double($0) }) else { return nil }
                let fraction = digits(3).flatMap { Double("0.\($0)") } ?? 0
                let time = minutes * 60 + seconds + fraction + offsetValue / 1000
                guard time.isFinite else { return nil }
                return LyricLine(time: max(0, time), text: text)
            }
        }
        return lines.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map { $0.element }
    }

    static func currentIndex(in lines: [LyricLine], at time: TimeInterval) -> Int? {
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= time { lower = middle + 1 } else { upper = middle }
        }
        return lower > 0 ? lower - 1 : nil
    }
}

struct Playlist: Codable, Identifiable {
    var id = UUID()
    var name: String
    var trackIDs: [UUID] = []
}

struct Library: Codable {
    var tracks: [Track] = []
    var favorites: Set<UUID> = []
    var playlists: [Playlist] = []
}

enum LibraryError: LocalizedError {
    case invalidURL, duplicate, invalidPlaylist, invalidLyrics, staleTrack

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "请输入有效的 HTTPS 音频直链。"
        case .duplicate: return "这个音频直链已在曲库中。"
        case .invalidPlaylist: return "歌单名称需为 1–40 个字符，且不能重复。"
        case .invalidLyrics: return "没有读到带时间戳的 LRC 歌词。请检查编码和格式。"
        case .staleTrack: return "所选歌曲已不在曲库中。"
        }
    }
}
