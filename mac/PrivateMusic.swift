import AVFoundation

@MainActor
final class PrivateMusic {
    private var player: AVAudioPlayer?
    private var tracks: [URL] = []
    private var current: Int?
    let folder: URL

    init(folder: URL) { self.folder = folder }

    enum Match { case played(String), missing, ambiguous }
    var hasSelection: Bool { player != nil }

    func play(_ request: MusicRequest) throws -> Match {
        let candidates = try library()
        let title = MusicRequest.normalized(request.title)
        let artist = request.artist.map(MusicRequest.normalized)
        guard !title.isEmpty else { return .missing }
        let matches = candidates.indices.filter { index in
            let file = candidates[index].deletingPathExtension().lastPathComponent
            let normalized = MusicRequest.normalized(file)
            if let artist {
                return [artist + " " + title, title + " by " + artist, title + " " + artist].contains(normalized)
            }
            if normalized == title { return true }
            let parts = file.components(separatedBy: " - ")
            return parts.count == 2 && MusicRequest.normalized(parts[1]) == title
        }
        guard let match = matches.first else { return .missing }
        guard matches.count == 1 else { return .ambiguous }
        tracks = candidates
        return .played(try play(match))
    }

    func run(_ operation: DesktopCommand.Media) throws -> String {
        switch operation {
        case .pause:
            guard let player else { return "Kidrah’s local player is idle." }
            player.pause()
            return "Paused local playback."
        case .resume, .toggle:
            if let player {
                if player.isPlaying && operation == .toggle {
                    player.pause()
                    return "Paused local playback."
                }
                guard player.play() else { throw CocoaError(.fileReadUnknown) }
                return "Playing local music."
            }
            tracks = try library()
            return try play(0)
        case .next, .previous:
            if tracks.isEmpty { tracks = try library() }
            let index = current ?? (operation == .next ? -1 : tracks.count)
            return try play(index + (operation == .next ? 1 : -1))
        }
    }

    private func library() throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let supported = Set(["mp3", "m4a", "wav", "aiff", "aac", "flac", "caf"])
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                           options: .skipsHiddenFiles)
            .filter { file in
                guard supported.contains(file.pathExtension.lowercased()),
                      let values = try? file.resourceValues(forKeys: keys) else { return false }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func play(_ index: Int) throws -> String {
        guard !tracks.isEmpty else { return "Add audio files to the Kidrah Music folder. Say open Kidrah Music to find it." }
        guard tracks.indices.contains(index) else { return "There are no more tracks in that direction." }
        let file = tracks[index]
        let next = try AVAudioPlayer(contentsOf: file)
        guard next.prepareToPlay(), next.play() else { throw CocoaError(.fileReadUnknown) }
        player?.stop()
        player = next
        current = index
        return "Playing \(file.deletingPathExtension().lastPathComponent)."
    }
}
