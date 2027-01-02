import Foundation
import SherpaOnnx

/// The voices: a few that come with the app, the voice files the owner adds, and the iPhone's own.
struct Voice: Identifiable, Hashable {
    let id: String
    let name: String

    static let iPhone = Voice(id: "iphone", name: "iPhone (basic)")
    /// The best-rated English ones of the engine's own voices.
    static let included = [
        Voice(id: "af_heart", name: "Heart"), Voice(id: "af_bella", name: "Bella"), Voice(id: "af_nicole", name: "Nicole (soft)"),
        Voice(id: "bf_emma", name: "Emma (British)"), Voice(id: "am_michael", name: "Michael"), Voice(id: "am_fenrir", name: "Fenrir"),
    ]
    /// Where each included voice is in the engine's voice file.
    static let places = ["af_heart": 3, "af_bella": 2, "af_nicole": 6, "bf_emma": 21, "am_michael": 16, "am_fenrir": 14]

    static func file(_ name: String) -> Voice { Voice(id: "file:" + name, name: name) }
    var fileName: String? { id.hasPrefix("file:") ? String(id.dropFirst(5)) : nil }
}

/// Voice files the owner added. One is 510 x 256 numbers that describe how a voice sounds to the Kokoro engine.
struct VoiceFiles {
    static let size = 510 * 256 * 4
    var folder = URL.applicationSupportDirectory.appending(path: "Voices")

    func all() -> [Voice] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "bin" }.map { .file($0.deletingPathExtension().lastPathComponent) }.sorted { $0.name < $1.name }
    }

    func url(_ name: String) -> URL { folder.appending(path: name + ".bin") }

    func add(_ source: URL) throws -> Voice {
        let open = source.startAccessingSecurityScopedResource()
        defer { if open { source.stopAccessingSecurityScopedResource() } }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 4_000_000 else { throw Self.wrongKind } // before reading a whole film into memory
        let numbers = try Self.numbers(in: Data(contentsOf: source))
        let name = source.deletingPathExtension().lastPathComponent.filter { $0.isLetter || $0.isNumber || " _-".contains($0) }
        let voice = Voice.file(name.isEmpty ? "My voice" : String(name.prefix(40)))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try numbers.write(to: url(voice.name), options: .atomic)
        return voice
    }

    func remove(_ voice: Voice) { if let name = voice.fileName { try? FileManager.default.removeItem(at: url(name)) } }

    static let wrongKind = CloudError(message: "That isn't a voice file this app can use. It takes Kokoro voices, which end in .pt or .bin. A recording, such as an MP3, isn't one.")

    /// The numbers in a .bin (nothing but the numbers) or a .pt (a zip with the numbers in it, uncompressed).
    static func numbers(in data: Data) throws -> Data {
        var found: Data?
        if data.count == size { found = data } else if data.starts(with: [0x50, 0x4B, 3, 4]) {
            var from = data.startIndex
            while found == nil, let header = data.range(of: Data([0x50, 0x4B, 3, 4]), in: from..<data.endIndex)?.lowerBound, data.endIndex - header >= 30 {
                func number(_ at: Int) -> Int { Int(data[header + at]) | Int(data[header + at + 1]) << 8 }
                let name = header + 30, start = name + number(26) + number(28)
                if start + size <= data.endIndex, number(8) == 0, String(decoding: data[name..<(name + number(26))], as: UTF8.self).hasSuffix("/data/0") {
                    found = Data(data[start..<(start + size)])
                }
                from = header + 4
            }
        }
        guard let found else { throw wrongKind }
        // Real voices stay well within this. Anything else would come out as noise.
        let fits = found.withUnsafeBytes { raw in
            (0..<(size / 4)).allSatisfy { abs(raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float32.self)) < 20 }
        }
        guard fits, found.contains(where: { $0 != 0 }) else { throw wrongKind }
        return found
    }
}

/// Speaks on the phone itself, with the Kokoro engine that is built into the app. Works without a connection.
actor PhoneVoice {
    static let shared = PhoneVoice()

    // Its own queue: a sentence takes a moment, and that must not hold up anything else.
    private let queue = DispatchSerialQueue(label: "voice", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static var isIncluded: Bool { EngineFiles().isComplete }

    private let engine = EngineFiles()
    private let files: VoiceFiles
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var loaded = ""

    init(files: VoiceFiles = VoiceFiles()) { self.files = files }

    /// Gets the engine ready, so the first answer doesn't wait for it.
    func warmUp(_ voice: String) { _ = try? wav("Hello.", voice: voice) }

    /// Seconds of work for each second of speech, lately. Above 1 she can't keep up with herself.
    private(set) static var pace: Double {
        get { UserDefaults.standard.object(forKey: "voicePace") as? Double ?? 0.5 }
        set { UserDefaults.standard.set(newValue, forKey: "voicePace") }
    }

    /// One piece of an answer as a WAV file.
    func wav(_ text: String, voice: String, speed: Double = 1) throws -> Data {
        try Task.checkCancellation() // she was stopped before this one's turn came
        let place = try place(of: voice), began = ContinuousClock.now
        guard let audio = tts?.generate(text: text, sid: place, speed: Float(speed)), audio.audio != nil, audio.n > 0 else {
            throw CloudError(message: "The voice engine couldn't say that.")
        }
        let length = Double(audio.n) / Double(audio.sampleRate)
        if length > 1 { Self.pace = Self.pace * 0.8 + (ContinuousClock.now - began) / .seconds(length) * 0.2 }
        return ClaudeVision.wav(audio.samples.map { Int16(max(-1, min(1, $0)) * 32767) }, rate: Int(audio.sampleRate))
    }

    func forget() { loaded = "" } // a voice file was replaced

    /// Loads what the voice needs and tells where the voice is in it.
    private func place(of voice: String) throws -> Int {
        guard engine.isComplete, var voices = engine.url("voices.bin") else {
            throw CloudError(message: "The voice engine isn't on this phone. Install the full version of the app once.")
        }
        let name = Voice(id: voice, name: "").fileName
        let need = name ?? "included"
        if tts == nil || loaded != need {
            tts = nil // two at once would be a lot of memory
            if let name {
                // The engine wants a file with all its voices, so his goes in the first one's place.
                var all = try Data(contentsOf: voices)
                let his = try Data(contentsOf: files.url(name))
                guard his.count == VoiceFiles.size, all.count > his.count else { throw VoiceFiles.wrongKind }
                all.replaceSubrange(0..<his.count, with: his)
                voices = URL.cachesDirectory.appending(path: "voices-\(UUID().uuidString).bin")
                try all.write(to: voices)
            }
            defer { if name != nil { try? FileManager.default.removeItem(at: voices) } } // it is in memory by then
            func path(_ file: String) -> String { engine.url(file)?.path(percentEncoded: false) ?? "" }
            let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: path("model.int8.onnx"), voices: voices.path(percentEncoded: false), tokens: path("tokens.txt"),
                dataDir: path("espeak-ng-data"), lexicon: path("lexicon-us-en.txt"))
            var config = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: 4))
            let new = SherpaOnnxOfflineTtsWrapper(config: &config)
            guard new.tts != nil else { throw CloudError(message: "The voice engine didn't start.") }
            tts = new
            loaded = need
        }
        return name == nil ? Voice.places[voice] ?? 3 : 0
    }

    /// The first sentence of an answer, in two if making all of it would keep him waiting for more than a second.
    nonisolated static func opening(_ text: String, pace: Double) -> [String] {
        guard Double(text.count) / 15 * pace > 1,
              let cut = text.indices.first(where: { ",;:".contains(text[$0]) && text.distance(from: text.startIndex, to: $0) >= 25 && text[$0...].dropFirst().first == " " }),
              text.distance(from: cut, to: text.endIndex) > 20 else { return [text] }
        return [String(text[...cut]), text[cut...].dropFirst().trimmingCharacters(in: .whitespaces)]
    }

    /// Whole sentences, so it sounds natural, and short ones together: the engine rushes very short ones.
    nonisolated static func pieces(_ text: String) -> [String] {
        var pieces: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty else { return }
            if let last = pieces.last, last.count < 40 { pieces[pieces.count - 1] = last + " " + sentence } else { pieces.append(sentence) }
        }
        return pieces.isEmpty ? [text] : pieces
    }
}
