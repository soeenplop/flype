import AVFoundation
import FlypeCore
import UIKit
import WebKit

/// Records and processes dictation directly inside the keyboard extension on iOS 26+.
///
/// iOS prevents keyboard extensions from recording with `AVAudioSession` directly, but a
/// hidden `WKWebView` calling `getUserMedia` captures in WebKit's media process under the
/// containing app's microphone permission (the same approach used by Hex and Pulpo).
/// The page streams 16-bit mono PCM back to Swift, which writes the audio file, drives
/// the level meter, and runs either Apple Speech or Cloud Speech followed by dictionary
/// correction and optional cloud cleanup.
///
/// One instance serves the whole extension process so a recreated keyboard controller
/// can keep following an active dictation.
@MainActor
final class InKeyboardDictation {
    enum CaptureMode: Equatable {
        case apple
        case cloud
    }

    enum Phase: Equatable {
        case starting
        case recording
        case processing
        case cleaning
        case finished(String)
        case failed(String)

        var sessionPhase: VoiceSessionState.Phase? {
            switch self {
            case .starting: .preparing
            case .recording: .recording
            case .processing: .processing
            case .cleaning: .cleaning
            case .finished, .failed: nil
            }
        }
    }

    static let shared = InKeyboardDictation()
    static let didChange = Notification.Name("one.binda.flype.keyboard.inKeyboardDictation")
    static let maximumSeconds: TimeInterval = 120
    /// First capture launches WebKit's media processes, which takes roughly one second.
    static let startTimeout: TimeInterval = 5

    private static var webCaptureRefused = false

    static var isSupported: Bool { !webCaptureRefused }

    private(set) var requestID: UUID?
    private(set) var phase: Phase?
    private(set) var inputLevel: Double = 0
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var lastSampleAt = Date()
    /// Non-nil when WebKit capture could not start, so the keyboard can fall back to the app.
    private(set) var startFailure: String?

    private let sessionID = UUID()
    private(set) weak var captureContainer: UIView?
    private var capture: WebAudioCapture?
    private var recording: AudioChunkRecording?
    private var mode: CaptureMode = .apple
    private var options = DictationOptions.current()
    private var fieldContext: DictationFieldContext?
    private var engine: (any SpeechRecognitionEngine)?
    private var dictionary = DictionarySnapshot()
    private let dictionaryCorrection = DictionaryCorrectionService()
    private let cleanup = TextCleanupService()
    private var preparationTask: Task<Void, Error>?
    private var pipelineTask: Task<Void, Never>?
    private var startTimer: Timer?
    private var limitTimer: Timer?

    private init() {
        Self.clearAbandonedAudio()
    }

    var isActive: Bool {
        guard requestID != nil, startFailure == nil, let phase else { return false }
        switch phase {
        case .starting, .recording, .processing, .cleaning: return true
        case .finished, .failed: return false
        }
    }

    var isRecordingOrStarting: Bool {
        guard requestID != nil, startFailure == nil else { return false }
        return phase == .starting || phase == .recording
    }

    /// Presents the in-keyboard dictation in the same shape as an app standby session for `RecordingLevelView`.
    var sessionState: VoiceSessionState? {
        guard let requestID, let sessionPhase = phase?.sessionPhase else { return nil }
        return VoiceSessionState(
            id: sessionID,
            phase: sessionPhase,
            dictationID: requestID,
            now: lastSampleAt,
            inputLevel: sessionPhase == .recording ? inputLevel : nil,
            recordingDuration: sessionPhase == .recording ? recordingDuration : nil)
    }

    func start(
        request: UUID, mode: CaptureMode, options: DictationOptions,
        fieldContext: DictationFieldContext, in container: UIView
    ) {
        cancel()
        requestID = request
        self.mode = mode
        self.options = options
        self.fieldContext = fieldContext
        phase = .starting
        inputLevel = 0
        recordingDuration = 0
        lastSampleAt = Date()
        startFailure = nil

        let engine: any SpeechRecognitionEngine =
            mode == .cloud
            ? CloudSpeechEngine(language: options.language)
            : AppleSpeechEngine(language: options.language)
        self.engine = engine

        // Prepare speech model, dictionary, and cloud connections while WebKit warms up and the user speaks.
        let dictionaryCorrection = self.dictionaryCorrection
        let language = options.language
        let warmCleanup =
            options.mode == .cleaned && CloudCleanup.isEnabled() && (try? CloudSessionVault.read()) != nil
        preparationTask = Task { [weak self] in
            let snapshot = (try? PersonalDictionaryStore.shared().snapshot()) ?? DictionarySnapshot()
            await MainActor.run { self?.dictionary = snapshot }
            try await engine.prepare()
            try Task.checkCancellation()
            if snapshot.entries.contains(where: { $0.enabled && $0.useForDictation }) {
                await dictionaryCorrection.prepare(language: language)
            }
            if warmCleanup {
                _ = try? await CloudSessionVault.validAccessToken()
                await SupabaseAPI().warmCleanup()
            }
            try Task.checkCancellation()
        }

        captureContainer = container
        startCapture(request: request, in: container, canRetry: true)
        notify()
    }

    private func startCapture(request: UUID, in container: UIView, canRetry: Bool) {
        let capture = self.capture ?? WebAudioCapture()
        self.capture = capture
        capture.attach(to: container)
        capture.onEvent = { [weak self] event in
            self?.handle(event, request: request, canRetry: canRetry)
        }
        Self.preferBuiltInMicrophone()
        capture.start()

        let timer = Timer(timeInterval: Self.startTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recoverStart("timed out", request: request, canRetry: canRetry)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        startTimer = timer
    }

    private func recoverStart(_ reason: String, request: UUID, canRetry: Bool) {
        guard requestID == request, phase == .starting else { return }
        guard canRetry, let container = captureContainer, container.window != nil else {
            failToStart(reason, request: request)
            return
        }
        startTimer?.invalidate()
        capture?.tearDown()
        capture = nil
        startCapture(request: request, in: container, canRetry: false)
    }

    func stop() {
        guard let request = requestID, phase == .recording else { return }
        finishRecording(request: request)
    }

    func cancel() {
        invalidateTimers()
        preparationTask?.cancel()
        preparationTask = nil
        pipelineTask?.cancel()
        pipelineTask = nil
        if let activeEngine = engine {
            engine = nil
            Task { await activeEngine.cancel() }
        }
        capture?.onEvent = nil
        capture?.stop()
        recording?.discard()
        recording = nil
        requestID = nil
        phase = nil
        inputLevel = 0
        recordingDuration = 0
        startFailure = nil
        fieldContext = nil
        Self.releaseAudioSession()
        notify()
    }

    func clearStartFailure() {
        requestID = nil
        phase = nil
        startFailure = nil
        notify()
    }

    func clearTerminalState() {
        guard !isActive else { return }
        requestID = nil
        phase = nil
        startFailure = nil
        notify()
    }

    /// Frees WebKit's processes on memory pressure when idle.
    func releaseIfIdle() {
        guard !isActive else { return }
        capture?.tearDown()
        capture = nil
    }

    // MARK: - Capture events

    private func handle(_ event: WebAudioCapture.Event, request: UUID, canRetry: Bool) {
        guard requestID == request else { return }
        switch event {
        case .started(let sampleRate):
            guard phase == .starting else { return }
            do {
                recording = try AudioChunkRecording(sampleRate: sampleRate, compressed: mode == .cloud)
            } catch {
                capture?.stop()
                failToStart("file: \(error.localizedDescription)", request: request)
                return
            }
            startTimer?.invalidate()
            startTimer = nil
            inputLevel = 0
            recordingDuration = 0
            lastSampleAt = Date()
            phase = .recording
            let limit = Timer(timeInterval: Self.maximumSeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
            RunLoop.main.add(limit, forMode: .common)
            limitTimer = limit
            notify()
        case .samples(let data):
            guard phase == .recording, let measurement = recording?.append(data) else { return }
            inputLevel = MicrophoneLevel.normalized(rms: Double(measurement.rms))
            recordingDuration = measurement.duration
            lastSampleAt = Date()
        case .failed(let message):
            if phase == .starting {
                if message.hasPrefix("NotAllowedError") { Self.webCaptureRefused = true }
                let transient = message.hasPrefix("AbortError") || message.hasPrefix("NotReadableError")
                recoverStart(message, request: request, canRetry: canRetry && transient)
            } else if phase == .recording {
                fail("Die Aufnahme wurde unterbrochen. Bitte versuche es erneut.", request: request)
            }
        case .processTerminated:
            capture = nil
            if phase == .starting {
                recoverStart("WebKit ended", request: request, canRetry: canRetry)
            } else if phase == .recording {
                fail("Die Aufnahme wurde unterbrochen. Bitte versuche es erneut.", request: request)
            }
        }
    }

    // MARK: - Recognition & Post-processing pipeline

    private func finishRecording(request: UUID) {
        invalidateTimers()
        capture?.onEvent = nil
        capture?.stop()
        Self.releaseAudioSession()
        guard let recording, let activeEngine = engine else {
            fail("Die Aufnahme konnte nicht gespeichert werden.", request: request)
            return
        }
        self.recording = nil
        let (audioURL, seconds) = recording.close()
        phase = .processing
        lastSampleAt = Date()
        notify()

        guard seconds >= 0.3,
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: audioURL.path)[.size] as? NSNumber)?
                .intValue,
            fileSize > 100
        else {
            try? FileManager.default.removeItem(at: audioURL)
            fail("Keine Sprache erkannt.", request: request)
            return
        }

        let preparation = preparationTask
        let options = self.options
        let fieldContext = self.fieldContext
        let dictionaryCorrection = self.dictionaryCorrection
        let cleanup = self.cleanup

        pipelineTask = Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: audioURL) }
            do {
                try await preparation?.value
                try Task.checkCancellation()
                guard let self, self.requestID == request else { return }
                self.preparationTask = nil

                let rawText = try await Self.withTimeout(seconds: 35) {
                    try await activeEngine.transcribe(file: audioURL)
                }
                .trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard self.requestID == request else { return }
                self.engine = nil
                guard !rawText.isEmpty else {
                    self.fail("Keine Sprache erkannt.", request: request)
                    return
                }

                let snapshot = self.dictionary
                var wordText = snapshot.applyingAliases(to: rawText)
                var soundAlikes: [DictionarySoundAlike] = []

                if snapshot.entries.contains(where: { $0.enabled && $0.useForDictation }) {
                    let inputForCorrection = wordText
                    if let corrected = try? await Self.withTimeout(
                        seconds: 8,
                        operation: {
                            try await dictionaryCorrection.correct(
                                inputForCorrection, file: audioURL, dictionary: snapshot)
                        })
                    {
                        try Task.checkCancellation()
                        guard self.requestID == request else { return }
                        wordText = corrected.text
                        soundAlikes = corrected.soundAlikes
                    }
                }
                try? FileManager.default.removeItem(at: audioURL)

                var finalText = wordText
                if options.mode == .cleaned && CloudCleanup.isEnabled(),
                    (try? CloudSessionVault.read()) != nil
                {
                    self.phase = .cleaning
                    self.lastSampleAt = Date()
                    self.notify()
                    let textToClean = wordText
                    let hints = soundAlikes
                    if let cleaned = try? await Self.withTimeout(
                        seconds: 15,
                        operation: {
                            let token = try await CloudSessionVault.validAccessToken()
                            return try await cleanup.clean(
                                textToClean, dictionary: snapshot, language: options.language, cloudToken: token,
                                fieldContext: fieldContext?.text, followingText: fieldContext?.following,
                                soundAlikes: hints)
                        })
                    {
                        try Task.checkCancellation()
                        guard self.requestID == request else { return }
                        finalText = cleaned
                    }
                }

                try Task.checkCancellation()
                guard self.requestID == request else { return }
                self.pipelineTask = nil
                self.phase = .finished(finalText)
                self.lastSampleAt = Date()
                self.notify()
            } catch is CancellationError {
                // Cancellation already cleaned up state.
            } catch {
                guard let self, !Task.isCancelled, self.requestID == request else { return }
                self.pipelineTask = nil
                let message =
                    (error as? LocalizedError)?.errorDescription
                    ?? "Die Transkription ist fehlgeschlagen. Bitte versuche es erneut."
                self.fail(message, request: request)
            }
        }
    }

    private func failToStart(_ reason: String, request: UUID) {
        guard requestID == request, phase == .starting else { return }
        invalidateTimers()
        preparationTask?.cancel()
        preparationTask = nil
        if let activeEngine = engine {
            engine = nil
            Task { await activeEngine.cancel() }
        }
        capture?.tearDown()
        capture = nil
        recording?.discard()
        recording = nil
        Self.releaseAudioSession()
        startFailure = reason
        phase = nil
        notify()
    }

    private func fail(_ message: String, request: UUID) {
        guard requestID == request else { return }
        invalidateTimers()
        preparationTask?.cancel()
        preparationTask = nil
        pipelineTask = nil
        if let activeEngine = engine {
            engine = nil
            Task { await activeEngine.cancel() }
        }
        capture?.onEvent = nil
        capture?.stop()
        recording?.discard()
        recording = nil
        Self.releaseAudioSession()
        phase = .failed(message)
        lastSampleAt = Date()
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func invalidateTimers() {
        startTimer?.invalidate()
        startTimer = nil
        limitTimer?.invalidate()
        limitTimer = nil
    }

    // MARK: - Audio session & cleanup

    /// Records from the built-in microphone and mixes with other audio so music or car
    /// Bluetooth does not switch into call audio, which pauses playback and stalls start.
    private static func preferBuiltInMicrophone() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord, mode: .default,
                options: [.mixWithOthers, .allowBluetoothA2DP, .defaultToSpeaker])
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try session.setPreferredInput(builtIn)
            }
        } catch {
            // WebKit still attempts capture with its own session configuration.
        }
    }

    private static func releaseAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func clearAbandonedAudio() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlypeAudio", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw TimeoutError()
            }
            guard let result = try await group.next() else { throw TimeoutError() }
            group.cancelAll()
            return result
        }
    }

    private struct TimeoutError: LocalizedError {
        var errorDescription: String? {
            "Die Spracherkennung hat nicht rechtzeitig geantwortet. Bitte starte eine neue Aufnahme."
        }
    }
}

/// Writes the page's 16-bit mono PCM chunks to a protected temporary file (.caf for Apple Speech, .m4a for Cloud).
private final class AudioChunkRecording {
    private let url: URL
    private var file: AVAudioFile?
    private let format: AVAudioFormat
    private var frames = 0

    init(sampleRate: Double, compressed: Bool) throws {
        guard sampleRate > 0,
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
        else { throw CocoaError(.featureUnsupported) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlypeAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = compressed ? "m4a" : "caf"
        url = directory.appendingPathComponent("dictation-\(UUID().uuidString).\(ext)")
        self.format = format
        let settings: [String: Any] =
            compressed
            ? [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 48_000,
            ]
            : format.settings
        file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    }

    func append(_ data: Data) -> (rms: Float, duration: TimeInterval)? {
        let count = data.count / 2
        guard count > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
            let target = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        var sum: Float = 0
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<count {
                let value = Float(Int16(littleEndian: samples[index])) / 32_768
                target[index] = value
                sum += value * value
            }
        }
        try? file?.write(from: buffer)
        frames += count
        let rms = (sum / Float(count)).squareRoot()
        return (rms, Double(frames) / format.sampleRate)
    }

    func close() -> (URL, TimeInterval) {
        file = nil
        return (url, Double(frames) / format.sampleRate)
    }

    func discard() {
        file = nil
        try? FileManager.default.removeItem(at: url)
    }
}

/// Hidden WKWebView capturing microphone audio through `getUserMedia` and posting 16-bit PCM chunks.
@MainActor
private final class WebAudioCapture: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    enum Event {
        case started(sampleRate: Double)
        case samples(Data)
        case failed(String)
        case processTerminated
    }

    var onEvent: ((Event) -> Void)?
    private let webView: WKWebView
    private var isLoaded = false
    private var startWhenLoaded = false
    private var needsLoad = true

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
        super.init()
        configuration.userContentController.add(WeakScriptMessageHandler(self), name: "flype")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false
        webView.isOpaque = false
        webView.accessibilityElementsHidden = true
        // WebKit suspends pages it considers invisible, so the view stays minimally visible.
        webView.alpha = 0.02
    }

    func attach(to container: UIView) {
        guard webView.superview !== container else { return }
        container.addSubview(webView)
    }

    func start() {
        guard isLoaded else {
            startWhenLoaded = true
            if needsLoad {
                needsLoad = false
                // getUserMedia needs a secure origin. Nothing is fetched over the network.
                webView.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard.flype.invalid/"))
            }
            return
        }
        webView.evaluateJavaScript("void flypeStart()")
    }

    func stop() {
        startWhenLoaded = false
        guard isLoaded else { return }
        webView.evaluateJavaScript("flypeStop()")
    }

    func tearDown() {
        onEvent = nil
        stop()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "flype")
        webView.removeFromSuperview()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        if startWhenLoaded {
            startWhenLoaded = false
            start()
        }
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoaded = false
        needsLoad = true
        // Termination can also happen between recordings, with no listener to discard this view.
        if let onEvent {
            tearDown()
            onEvent(.processTerminated)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "started":
            onEvent?(.started(sampleRate: (body["rate"] as? Double) ?? 48_000))
        case "pcm":
            guard let encoded = body["data"] as? String, let data = Data(base64Encoded: encoded) else { return }
            onEvent?(.samples(data))
        case "error":
            onEvent?(.failed((body["message"] as? String) ?? "unknown"))
        default:
            break
        }
    }

    /// Raw voice without echo cancellation or noise suppression so speech models hear the full signal.
    private static let page = """
        <!doctype html><meta charset="utf-8"><script>
        // Each start takes a generation; a superseded start releases what it opened instead of leaking tracks.
        let context = null, stream = null, source = null, processor = null, generation = 0;
        const post = (message) => webkit.messageHandlers.flype.postMessage(message);
        const constraints = { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false };
        const release = (media) => { if (media) media.getTracks().forEach((track) => track.stop()); };
        async function builtInMicrophone() {
          const inputs = (await navigator.mediaDevices.enumerateDevices()).filter((device) => device.kind === "audioinput");
          const found = inputs.find((device) => /iphone|ipad|built-in/i.test(device.label));
          return found ? found.deviceId : null;
        }
        let startupTimer = null;
        async function flypeStart(retried = false) {
          flypeStop();
          const mine = generation;
          let media = null, audio = null;
          const current = () => mine === generation;
          try {
            media = await navigator.mediaDevices.getUserMedia({ audio: constraints });
            if (!current()) return release(media);
            const builtIn = await builtInMicrophone().catch(() => null);
            if (!current()) return release(media);
            if (builtIn && media.getAudioTracks()[0].getSettings().deviceId !== builtIn) {
              release(media);
              media = await navigator.mediaDevices.getUserMedia({ audio: { ...constraints, deviceId: { ideal: builtIn } } });
              if (!current()) return release(media);
            }
            audio = new AudioContext();
            stream = media;
            context = audio;
            // WebKit can resume without delivering input, or send only digital zeros.
            // Reopen once before Swift's five-second fallback. Stop owns pending audio too.
            let started = false;
            if (!retried) {
              startupTimer = setTimeout(() => {
                if (current() && !started) flypeStart(true);
              }, 1500);
            }
            await audio.resume();
            if (!current()) return;
            source = audio.createMediaStreamSource(media);
            processor = audio.createScriptProcessor(2048, 1, 1);
            processor.onaudioprocess = (event) => {
              if (!current()) return;
              const input = event.inputBuffer.getChannelData(0);
              const pcm = new Int16Array(input.length);
              for (let i = 0; i < input.length; i++) {
                const sample = Math.max(-1, Math.min(1, input[i]));
                pcm[i] = sample < 0 ? sample * 0x8000 : sample * 0x7fff;
              }
              if (!started) {
                if (!pcm.some(sample => sample !== 0)) return;
                started = true;
                clearTimeout(startupTimer);
                post({ type: "started", rate: audio.sampleRate });
              }
              const bytes = new Uint8Array(pcm.buffer);
              let binary = "";
              for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
              post({ type: "pcm", data: btoa(binary) });
            };
            source.connect(processor);
            processor.connect(audio.destination);
          } catch (error) {
            if (!current()) { release(media); if (audio) audio.close().catch(() => {}); return; }
            flypeStop();
            release(media);
            if (audio) audio.close().catch(() => {});
            post({ type: "error", message: (error && error.name ? error.name + ": " + error.message : String(error)) });
          }
        }
        function flypeStop() {
          generation++;
          clearTimeout(startupTimer);
          try { if (processor) processor.disconnect(); if (source) source.disconnect(); } catch (e) {}
          release(stream);
          if (context) context.close().catch(() => {});
          context = stream = source = processor = null;
        }
        </script>
        """
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
