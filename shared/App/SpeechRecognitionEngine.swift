import AVFoundation
import FlypeCore
import Foundation
import Speech

protocol SpeechRecognitionEngine: Actor {
    func prepare() async throws
    func transcribe(file: URL) async throws -> String
    func cancel() async
}

actor AppleSpeechEngine: SpeechRecognitionEngine {
    /// The simulator lists languages for DictationTranscriber, but has no assets to run them.
    static func isAvailable(language: FlypeLanguage) async -> Bool {
        #if targetEnvironment(simulator)
            return false
        #else
            let locale = Locale(identifier: language.localeIdentifier)
            if SpeechTranscriber.isAvailable, await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil {
                return true
            }
            return await DictationTranscriber.supportedLocale(equivalentTo: locale) != nil
        #endif
    }
    private let language: FlypeLanguage
    init(language: FlypeLanguage = .de) { self.language = language }
    private var transcriber: SpeechTranscriber?
    private var fallback: DictationTranscriber?
    private var analyzer: SpeechAnalyzer?
    func prepare() async throws {
        transcriber = nil
        fallback = nil
        let locale = Locale(identifier: language.localeIdentifier)
        let module: any SpeechModule
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        {
            let value = SpeechTranscriber(locale: supported, preset: .transcription)
            transcriber = value
            module = value
        } else if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let value = DictationTranscriber(locale: supported, preset: .longDictation)
            fallback = value
            module = value
        } else {
            throw RecognitionError.unavailable
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
    }
    func transcribe(file: URL) async throws -> String {
        let transcriber = self.transcriber
        let fallback = self.fallback
        let module: any SpeechModule
        if let transcriber {
            module = transcriber
        } else if let fallback {
            module = fallback
        } else {
            throw RecognitionError.unavailable
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        self.analyzer = analyzer
        let collector = Task {
            var text = ""
            if let transcriber {
                for try await result in transcriber.results { text += String(result.text.characters) }
            } else if let fallback {
                for try await result in fallback.results { text += String(result.text.characters) }
            }
            return text
        }
        defer {
            collector.cancel()
            self.analyzer = nil
            self.transcriber = nil
            self.fallback = nil
        }
        try await analyzer.start(inputAudioFile: AVAudioFile(forReading: file), finishAfterFile: true)
        let text = try await collector.value
        try Task.checkCancellation()
        return text
    }
    func cancel() async {
        let current = analyzer
        analyzer = nil
        transcriber = nil
        fallback = nil
        await current?.cancelAndFinishNow()
    }
}

/// Transcribes audio through Flype's cloud-transcribe Edge Function (OpenAI gpt-4o-transcribe).
/// Runs in both the main apps and the iOS keyboard extension using the shared Keychain session.
actor CloudSpeechEngine: SpeechRecognitionEngine {
    private let language: FlypeLanguage
    private let api: SupabaseAPI
    private let tokenProvider: @Sendable () async throws -> String

    init(
        language: FlypeLanguage = .de,
        api: SupabaseAPI = SupabaseAPI(),
        tokenProvider: @escaping @Sendable () async throws -> String = {
            try await CloudSessionVault.validAccessToken()
        }
    ) {
        self.language = language
        self.api = api
        self.tokenProvider = tokenProvider
    }

    func prepare() async throws {
        _ = try await tokenProvider()
        await api.warmTranscribe()
    }

    func transcribe(file: URL) async throws -> String {
        let token = try await tokenProvider()
        try Task.checkCancellation()
        let (audio, filename, mimeType, duration) = try Self.prepareAudioPayload(from: file)
        guard duration >= 0.3, audio.count > 100 else { throw RecognitionError.noSpeech }
        try Task.checkCancellation()
        return try await api.transcribeDictation(
            token: token, audio: audio, filename: filename, mimeType: mimeType,
            language: language, duration: duration)
    }

    func cancel() async {
        // Cancellation propagates through the Swift task.
    }

    private static func prepareAudioPayload(from file: URL) throws -> (Data, String, String, TimeInterval) {
        let source = try AVAudioFile(forReading: file)
        let format = source.processingFormat
        let duration = format.sampleRate > 0 ? Double(source.length) / format.sampleRate : 0
        if file.pathExtension.lowercased() == "m4a" {
            return (try Data(contentsOf: file), "dictation.m4a", "audio/mp4", duration)
        }
        let encodedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("flype-upload-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: encodedURL) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderBitRateKey: 48_000,
        ]
        do {
            let writer = try AVAudioFile(
                forWriting: encodedURL, settings: settings,
                commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
                throw RecognitionError.unavailable
            }
            while source.framePosition < source.length {
                try source.read(into: buffer)
                if buffer.frameLength == 0 { break }
                try writer.write(from: buffer)
            }
        }
        return (try Data(contentsOf: encodedURL), "dictation.m4a", "audio/mp4", duration)
    }
}

enum RecognitionError: LocalizedError {
    case unavailable, noSpeech
    var errorDescription: String? {
        switch self {
        case .unavailable: "Das ausgewählte lokale Sprachmodell ist momentan nicht verfügbar."
        case .noSpeech: "Keine Sprache erkannt."
        }
    }
}
