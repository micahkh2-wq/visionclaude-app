import MediaPlayer

/// The Music app: play, pause, skip, and what is on. A song that isn't in his library is looked up in Apple's public song
/// search; playing it needs his Apple Music subscription.
@MainActor
final class MusicPlayer {
    static let shared = MusicPlayer()
    private lazy var player = MPMusicPlayerController.systemMusicPlayer
    private var isHushed = false

    static var isAllowed: Bool { MPMediaLibrary.authorizationStatus() == .authorized }

    func open(_ screen: OnScreen) async throws {
        try screen.needs("your music", unless: MPMediaLibrary.authorizationStatus() != .notDetermined)
        guard await MPMediaLibrary.requestAuthorization() == .authorized else { throw CloudError(message: "I may not use your music. Allow Media & Apple Music for Sidekick in iPhone Settings.") }
    }

    /// Quiet while he talks with her. It goes on after that, unless he had it paused or changed.
    func hush() {
        guard Self.isAllowed, player.playbackState == .playing else { return }
        player.pause()
        isHushed = true
    }

    func goOn() {
        guard isHushed else { return }
        isHushed = false
        player.play()
    }

    /// Playing, or about to go on.
    var isOn: Bool { Self.isAllowed && (player.playbackState == .playing || isHushed) }

    var now: String {
        guard let song = player.nowPlayingItem else { return "Nothing is on in the Music app." }
        let state = player.playbackState == .playing || isHushed ? "Playing" : "Paused"
        return "\(state) in the Music app: \(song.title ?? "something without a title") by \(song.artist ?? "someone unknown")" + (song.albumTitle.map { ", from \($0)" } ?? "")
    }

    func control(_ what: String) throws {
        isHushed = false
        switch what {
        case "pause": player.pause()
        case "resume": player.play()
        case "next":
            player.skipToNextItem()
            player.play()
        case "previous":
            player.skipToPreviousItem()
            player.play()
        case "restart":
            player.skipToBeginning()
            player.play()
        default: throw CloudError(message: PhoneAction.tooOld)
        }
    }

    /// `kind`: song, artist, album or playlist.
    func play(_ words: String, kind: String, shuffle: Bool) async throws {
        isHushed = false
        if let own = own(words, kind) { player.setQueue(with: own) } else {
            guard kind != "playlist" else { throw CloudError(message: "I can't find a playlist called \(words).") }
            player.setQueue(with: try await Self.search(words, kind))
        }
        player.shuffleMode = shuffle ? .songs : .off
        do { try await player.prepareToPlay() } catch { throw CloudError(message: "The Music app didn't play \(words). That needs your Apple Music subscription.") }
        player.play()
    }

    private func own(_ words: String, _ kind: String) -> MPMediaItemCollection? {
        let query = kind == "playlist" ? MPMediaQuery.playlists() : kind == "album" ? .albums() : kind == "artist" ? .artists() : .songs()
        let property = kind == "playlist" ? MPMediaPlaylistPropertyName : kind == "album" ? MPMediaItemPropertyAlbumTitle : kind == "artist" ? MPMediaItemPropertyArtist : MPMediaItemPropertyTitle
        query.addFilterPredicate(MPMediaPropertyPredicate(value: words, forProperty: property, comparisonType: kind == "song" ? .equalTo : .contains))
        if let playlist = query.collections?.first, kind == "playlist" { return playlist }
        return query.items.flatMap { $0.isEmpty ? nil : MPMediaItemCollection(items: $0) }
    }

    nonisolated static func address(_ words: String, _ kind: String) -> URL {
        var link = URLComponents(string: "https://itunes.apple.com/search")!
        link.queryItems = [.init(name: "term", value: words), .init(name: "media", value: "music"), .init(name: "entity", value: "song"), .init(name: "limit", value: kind == "song" ? "1" : "25")]
        if kind != "song" { link.queryItems?.append(.init(name: "attribute", value: kind == "album" ? "albumTerm" : "artistTerm")) }
        return link.url!
    }

    nonisolated static func ids(in data: Data) -> [String] {
        struct Songs: Decodable { struct Song: Decodable { let trackId: Int? }; let results: [Song] }
        return (try? JSONDecoder().decode(Songs.self, from: data))?.results.compactMap { $0.trackId.map(String.init) } ?? []
    }

    nonisolated private static func search(_ words: String, _ kind: String) async throws -> [String] {
        let data: Data
        do { (data, _) = try await URLSession.shared.data(from: address(words, kind)) } catch { throw CloudError(message: "I can't reach Apple's songs right now.") }
        let found = ids(in: data)
        guard !found.isEmpty else { throw CloudError(message: "I can't find \(words) in Apple Music.") }
        return found
    }
}

extension Hands {
    func addMusic() {
        let music = MusicPlayer.shared
        addLook("music", words: "playing|this song|(?:what|which) song|who sings", allowed: { MusicPlayer.isAllowed }) { [screen] _, _ in
            try await music.open(screen)
            return .text(music.now)
        }
        // After her answer: otherwise both would sound at once.
        add("music", late: true) { [screen, weak self] input in
            try await music.open(screen)
            let what = input["what"] as? String ?? "resume"
            if what != "pause" { self?.besideMusic?() }
            guard what == "play" else { return try music.control(what) }
            try await music.play(input["words"] as? String ?? "", kind: input["kind"] as? String ?? "song", shuffle: input["shuffle"] as? Bool ?? false)
        }
    }
}
