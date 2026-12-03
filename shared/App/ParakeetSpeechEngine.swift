import FlypeSpeech
import Foundation

actor ParakeetSpeechEngine: SpeechRecognitionEngine {
    static let runtime = ParakeetRuntime()
    func prepare() async throws {
        let directory = try await ParakeetModelStore.shared.installedDirectory()
        try await Self.runtime.prepare(directory: directory)
    }
    func transcribe(file: URL) async throws -> String { try await Self.runtime.transcribe(file: file) }
    func cancel() async {
        // Cancellation propagates through the task; results are operation-ID guarded.
    }
    static func unload() async throws { try await runtime.unload() }
}
