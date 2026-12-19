import AudioToolbox
import AVFoundation
import NaturalLanguage
import Observation
import PhononTTS
import Speech
import SwiftUI

/// Explicit voice conversation state so UI, mic, and speaker can never fight each other.
enum VoicePhase: Equatable {
    case idle
    case loading
    case listening
    case thinking
    case speaking
}

/// Manages on-device speech recognition (STT), Phonon 40m Arabic Neural Engine TTS,
/// exact hardware playback completion tracking, and echo-safe user barge-in.
@MainActor @Observable
final class Voice {
    private(set) var phase: VoicePhase = .idle
    private(set) var isListening = false
    private(set) var isSpeaking = false
    private(set) var heard = ""
    private(set) var phononStatus = ""
    private(set) var phononVoices: [String] = []
    private(set) var phononLoading = false
    /// Live normalized volume (0...1) from mic input or speaker playback for the orb animation.
    private(set) var audioLevel: Double = 0
    /// True while VoiceModeSheet is open; enables unified `.voiceChat` AEC session + barge-in.
    var handsFreeMode = false
    var isPhononReady: Bool { phonon != nil }
    var problem: String?

    @ObservationIgnored var audioFreed: () -> Void = {}
    /// Invoked once when an utterance truly finishes playing its LAST audio sample to the speaker.
    @ObservationIgnored var onSpeechFinished: (@MainActor () -> Void)?
    /// Invoked when the user speaks over the assistant (barge-in) with an optional early transcript.
    @ObservationIgnored var onBargeIn: (@MainActor (String) -> Void)?

    @ObservationIgnored private let audioIO = SharedVoiceAudioIO()
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private lazy var watcher = SpeechWatcher { [weak self] utt in
        guard let self, self.activeAppleUtterance === utt else { return }
        self.activeAppleUtterance = nil
        self.finishSpeaking(utteranceID: self.activeUtteranceID, completed: true)
    }
    @ObservationIgnored private var activeAppleUtterance: AVSpeechUtterance?

    @ObservationIgnored private var phonon: Phonon?
    @ObservationIgnored private var phononTask: Task<Void, Never>?
    @ObservationIgnored private var quietTask: Task<Void, Never>?
    @ObservationIgnored private var bargeInMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var speechRecognitionSession: RecognitionSession?

    // Monotonic generation tokens prevent ANY cancelled task or stale callback from cutting off new audio.
    @ObservationIgnored private var activeUtteranceID: UInt64 = 0
    @ObservationIgnored private var activeListenID: UInt64 = 0
    @ObservationIgnored private var activeUtteranceIsFiller = false
    @ObservationIgnored private var currentSpokenText = ""
    @ObservationIgnored private var speechStartedAt: Date = .distantPast
    @ObservationIgnored private var bargeInPendingTranscript = ""
    @ObservationIgnored private var bargeInArmed = false
    @ObservationIgnored private var voiceSpeechFrames = 0

    init() {
        audioIO.onLevel = { [weak self] level in
            Task { @MainActor in
                guard let self else { return }
                // Smooth fast-attack, gentle-decay envelope for crisp orb motion.
                let blended = level > self.audioLevel ? (self.audioLevel * 0.3 + level * 0.7) : (self.audioLevel * 0.8 + level * 0.2)
                self.audioLevel = blended
            }
        }
        audioIO.onPlaybackDrained = { [weak self] uttID in
            Task { @MainActor in
                guard let self, self.activeUtteranceID == uttID else { return }
                self.finishSpeaking(utteranceID: uttID, completed: true)
            }
        }
    }

    // MARK: - Phonon 40m Arabic Loading

    func ensurePhononLoaded() async {
        guard phonon == nil, !phononLoading else { return }
        guard let bundled = Bundle.main.url(forResource: "PhononARCoreML", withExtension: nil) else {
            phononStatus = "Phonon error: missing bundle"
            return
        }
        phononLoading = true
        if handsFreeMode { phase = .loading }
        phononStatus = ""
        do {
            let dir = try PhononModels.install(bundled: bundled)
            let loaded = try await Phonon.load(models: dir, language: .arabic)
            phonon = loaded
            phononVoices = loaded.voices
            phononStatus = ""
        } catch {
            phononStatus = "Phonon error: \((error as? PhononError)?.description ?? String(describing: error))"
        }
        phononLoading = false
        if phase == .loading { phase = .idle }
    }

    func playStartListeningChime() {
        AudioServicesPlaySystemSound(1113)
    }

    // MARK: - Listening (STT)

    /// Listens until silence is detected, then calls `finish` with the recognized text.
    func listen(initialText: String = "", silenceSeconds: Double = 1.0, then finish: @escaping @MainActor (String) -> Void) async {
        stopSpeaking(notifyAudioFreed: false)
        stopBargeInMonitor()

        guard await Self.allowed() else {
            problem = L("اسمح بالميكروفون والتعرّف على الكلام من إعدادات iOS.", "Allow the microphone and speech recognition in iOS Settings.")
            phase = .idle
            return
        }
        guard let recognizer = Self.makeRecognizer() else {
            problem = L("التعرّف المحلي على هذه اللغة غير متوفر. أضف لغة الإملاء من إعدادات لوحة المفاتيح.", "On-device recognition for this language is missing. Add it under Dictation in Keyboard settings.")
            phase = .idle
            return
        }

        // Cancel any previous listen session cleanly using a fresh generation token.
        stopListeningInternal(notifyAudioFreed: false)
        activeListenID &+= 1
        let myListenID = activeListenID

        heard = initialText
        isListening = true
        phase = .listening

        do {
            try audioIO.prepareSession(voiceChat: handsFreeMode)
            let session = try RecognitionSession(recognizer: recognizer)
            speechRecognitionSession = session

            session.start { [weak self] text, isFinal, error in
                Task { @MainActor in
                    guard let self, self.activeListenID == myListenID, self.isListening else { return }
                    if let text, !text.isEmpty {
                        self.heard = text
                        self.armSilence(listenID: myListenID, seconds: silenceSeconds, finish: finish)
                    }
                    if isFinal {
                        self.endListening(listenID: myListenID, finish: finish)
                    } else if let error {
                        // Ignore harmless cancellation/timeout errors when nothing was spoken yet.
                        let ns = error as NSError
                        if !self.heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.endListening(listenID: myListenID, finish: finish)
                        } else if ns.domain == "kAFAssistantErrorDomain" && ns.code == 1110 {
                            // No speech detected yet; let the initial timeout handle it cleanly.
                            return
                        } else {
                            self.stopListeningInternal(notifyAudioFreed: true)
                        }
                    }
                }
            }

            try audioIO.startMicTap { [weak session] buffer in
                session?.append(buffer)
            }
            armSilence(listenID: myListenID, seconds: initialText.isEmpty ? 9.0 : silenceSeconds, finish: finish)
        } catch {
            problem = error.localizedDescription
            stopListeningInternal(notifyAudioFreed: true)
        }
    }

    private func armSilence(listenID: UInt64, seconds: Double, finish: @escaping @MainActor (String) -> Void) {
        quietTask?.cancel()
        quietTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.endListening(listenID: listenID, finish: finish)
            }
        }
    }

    private func endListening(listenID: UInt64, finish: @escaping @MainActor (String) -> Void) {
        guard isListening, activeListenID == listenID else { return }
        let finalText = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        stopListeningInternal(notifyAudioFreed: true)
        if !finalText.isEmpty {
            finish(finalText)
        }
    }

    func stopListening() {
        stopListeningInternal(notifyAudioFreed: true)
    }

    private func stopListeningInternal(notifyAudioFreed: Bool) {
        activeListenID &+= 1
        quietTask?.cancel()
        quietTask = nil
        speechRecognitionSession?.stop()
        speechRecognitionSession = nil
        audioIO.stopMicTap()
        isListening = false
        if !isSpeaking && !phononLoading {
            phase = .idle
            audioLevel = 0
        }
        if notifyAudioFreed { audioFreed() }
    }

    // MARK: - Speaking (Phonon 40m Arabic ANE + Apple Fallback)

    func speak(_ text: String, voiceID: String? = nil, isFiller: Bool = false) {
        let plain = text
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "[*_`#>|]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return }

        // Stop any active mic capture first so we cleanly transition to speaking (and avoid races).
        stopListeningInternal(notifyAudioFreed: false)
        stopSpeaking(notifyAudioFreed: false)

        activeUtteranceID &+= 1
        let myUtteranceID = activeUtteranceID
        activeUtteranceIsFiller = isFiller
        currentSpokenText = plain
        speechStartedAt = Date()
        isSpeaking = true
        phase = .speaking

        let preferred = voiceID ?? UserDefaults.standard.string(forKey: "preferredVoiceID") ?? ""
        let isArabicText = plain.unicodeScalars.contains {
            (0x0600...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) || (0x08A0...0x08FF).contains($0.value)
        }
        let wantsPhonon = preferred.isEmpty || preferred.hasPrefix("phonon:")

        // Path A: Real on-device Phonon 40m Arabic via Apple Neural Engine!
        if wantsPhonon, isArabicText, let phonon {
            do {
                try audioIO.prepareSession(voiceChat: handsFreeMode)
                try audioIO.beginPlayback(utteranceID: myUtteranceID)
            } catch {
                phononStatus = "Phonon audio error: \((error as? PhononError)?.description ?? String(describing: error))"
                finishSpeaking(utteranceID: myUtteranceID, completed: false)
                return
            }

            // Enable echo-safe user barge-in monitor ONLY in hands-free voice mode (and never for tiny fillers).
            if handsFreeMode && !isFiller {
                startBargeInMonitor(forUtteranceID: myUtteranceID, spokenText: plain)
            }

            phononTask = Task { [weak self] in
                do {
                    for try await chunk in phonon.stream(plain) {
                        if Task.isCancelled { return }
                        guard let self else { return }
                        await MainActor.run {
                            guard self.activeUtteranceID == myUtteranceID else { return }
                            self.audioIO.enqueue(chunk, utteranceID: myUtteranceID)
                        }
                    }
                    // Crucial: only mark the stream finished. `audioIO` fires `onPlaybackDrained`
                    // when the LAST scheduled PCM buffer actually finishes playing out of the speaker!
                    await MainActor.run {
                        guard let self, self.activeUtteranceID == myUtteranceID else { return }
                        self.audioIO.markStreamEnded(utteranceID: myUtteranceID)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    await MainActor.run {
                        guard let self, self.activeUtteranceID == myUtteranceID else { return }
                        self.phononStatus = "Phonon play error: \((error as? PhononError)?.description ?? String(describing: error))"
                        self.finishSpeaking(utteranceID: myUtteranceID, completed: false)
                    }
                }
            }
            return
        }

        // Path B: User wants Phonon Arabic, and it's still compiling/loading on first launch.
        if wantsPhonon, isArabicText, phonon == nil {
            isSpeaking = false
            phase = .loading
            Task { [weak self] in
                await self?.ensurePhononLoaded()
                await MainActor.run {
                    guard let self, self.activeUtteranceID == myUtteranceID, self.phonon != nil else { return }
                    self.speak(text, voiceID: voiceID, isFiller: isFiller)
                }
            }
            return
        }

        // Path C: Apple AVSpeechSynthesizer (English or user explicitly picked an Apple voice).
        try? audioIO.prepareSession(voiceChat: handsFreeMode)
        synthesizer.delegate = watcher
        let utt = AVSpeechUtterance(string: plain)
        activeAppleUtterance = utt
        let language = isArabicText ? "ar-SA" : (NLLanguageRecognizer.dominantLanguage(for: plain)?.rawValue ?? "en")
        if !preferred.isEmpty, !preferred.hasPrefix("phonon:"), let chosen = AVSpeechSynthesisVoice(identifier: preferred) {
            utt.voice = chosen
        } else {
            utt.voice = AVSpeechSynthesisVoice(language: language)
        }
        if handsFreeMode && !isFiller {
            startBargeInMonitor(forUtteranceID: myUtteranceID, spokenText: plain)
        }
        synthesizer.speak(utt)
    }

    func speakFiller(_ text: String) {
        guard !isSpeaking else { return }
        speak(text, isFiller: true)
    }

    func previewVoice(_ voice: AVSpeechSynthesisVoice) {
        stopSpeaking()
        let sample = voice.language.hasPrefix("ar")
            ? "أهلاً بك في DuoLM! هذا مثال لصوتي داخل التطبيق."
            : "Hello from DuoLM! This is a preview of my voice."
        activeUtteranceID &+= 1
        activeUtteranceIsFiller = true
        currentSpokenText = sample
        let utterance = AVSpeechUtterance(string: sample)
        activeAppleUtterance = utterance
        utterance.voice = voice
        try? audioIO.prepareSession(voiceChat: false)
        synthesizer.delegate = watcher
        isSpeaking = true
        phase = .speaking
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        stopSpeaking(notifyAudioFreed: true)
    }

    private func stopSpeaking(notifyAudioFreed: Bool) {
        activeUtteranceID &+= 1
        activeAppleUtterance = nil
        phononTask?.cancel()
        phononTask = nil
        stopBargeInMonitor()
        audioIO.stopPlayback()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        activeUtteranceIsFiller = false
        currentSpokenText = ""
        isSpeaking = false
        if !isListening && !phononLoading {
            phase = .idle
            audioLevel = 0
        }
        if notifyAudioFreed { audioFreed() }
    }

    /// Called strictly once per utterance when playback truly completes (all buffers played back) or fails.
    private func finishSpeaking(utteranceID: UInt64, completed: Bool) {
        guard activeUtteranceID == utteranceID else { return }
        let wasFiller = activeUtteranceIsFiller
        activeUtteranceID &+= 1
        phononTask = nil
        stopBargeInMonitor()
        activeUtteranceIsFiller = false
        currentSpokenText = ""
        isSpeaking = false
        audioLevel = 0
        if !isListening && !phononLoading { phase = .idle }
        audioFreed()
        if completed && !wasFiller {
            onSpeechFinished?()
        }
    }

    // MARK: - Echo-Safe User Barge-In Monitor

    /// Watches the AEC-processed microphone while DuoLM speaks.
    /// Triggers an interrupt ONLY if:
    /// 1) Initial 0.6s grace period has passed (prevents chime / onset bounce), AND
    /// 2) Recognizer hears real words NOT present in `spokenText` (anti-echo check!), OR
    /// 3) Sustained loud voice energy (> 0.36 normalized RMS for >= 450 ms).
    private func startBargeInMonitor(forUtteranceID uttID: UInt64, spokenText: String) {
        stopBargeInMonitor()
        bargeInArmed = false
        voiceSpeechFrames = 0
        bargeInPendingTranscript = ""

        let normalizedSpoken = Self.normalizeForEchoCheck(spokenText)
        let recognizer = Self.makeRecognizer()

        bargeInMonitorTask = Task { [weak self] in
            // 0.65s grace period so the opening syllable never self-triggers barge-in.
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.activeUtteranceID == uttID, self.isSpeaking, self.handsFreeMode else { return }
                self.bargeInArmed = true
                let session = recognizer.flatMap { try? RecognitionSession(recognizer: $0) }
                self.speechRecognitionSession = session

                session?.start { [weak self] text, _, _ in
                    Task { @MainActor in
                        guard let self, self.activeUtteranceID == uttID, self.isSpeaking, self.bargeInArmed else { return }
                        guard let text, !text.isEmpty else { return }
                        let candidate = Self.normalizeForEchoCheck(text)
                        let words = candidate.split(separator: " ").map(String.init)
                        guard !words.isEmpty else { return }

                        // Explicit stop words interrupt immediately even as a single word.
                        let stopWords: Set<String> = ["وقف", "توقف", "اسكت", "لحظة", "استنى", "انتظر", "اسمع", "خلاص", "stop", "wait", "pause", "hey"]
                        let hasStopWord = words.contains { stopWords.contains($0) }
                        // Otherwise require >= 2 words that are NOT a substring of what the speaker is saying right now.
                        let novelWords = words.filter { $0.count >= 2 && !normalizedSpoken.contains($0) }
                        if hasStopWord || novelWords.count >= 2 {
                            let carryOver = (hasStopWord && novelWords.isEmpty) ? "" : text
                            self.triggerBargeIn(capturedText: carryOver)
                        }
                    }
                }

                do {
                    try self.audioIO.startMicTap { [weak self, weak session] buffer in
                        session?.append(buffer)
                        let rms = SharedVoiceAudioIO.rmsLevel(of: buffer)
                        Task { @MainActor in
                            guard let self, self.activeUtteranceID == uttID, self.isSpeaking, self.bargeInArmed else { return }
                            // Secondary acoustic guard: only sustained loud near-field speech above AEC residual.
                            if rms > 0.42 {
                                self.voiceSpeechFrames += 1
                                if self.voiceSpeechFrames >= 14 {
                                    self.triggerBargeIn(capturedText: "")
                                }
                            } else {
                                self.voiceSpeechFrames = max(0, self.voiceSpeechFrames - 1)
                            }
                        }
                    }
                } catch {
                    // Barge-in is best-effort; if mic tap fails, tap-to-interrupt still works cleanly.
                }
            }
        }
    }

    private func triggerBargeIn(capturedText: String) {
        guard isSpeaking else { return }
        stopSpeaking(notifyAudioFreed: false)
        onBargeIn?(capturedText)
    }

    private func stopBargeInMonitor() {
        bargeInMonitorTask?.cancel()
        bargeInMonitorTask = nil
        bargeInArmed = false
        voiceSpeechFrames = 0
        if !isListening {
            speechRecognitionSession?.stop()
            speechRecognitionSession = nil
            audioIO.stopMicTap()
        }
    }

    // MARK: - Helpers

    static var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("ar") || $0.language.hasPrefix("en") }
            .sorted {
                if $0.language.hasPrefix("ar") != $1.language.hasPrefix("ar") {
                    return $0.language.hasPrefix("ar")
                }
                return $0.name < $1.name
            }
    }

    private static func makeRecognizer() -> SFSpeechRecognizer? {
        let locale = Locale(identifier: AppLanguage.isArabic ? "ar-SA" : "en-US")
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            return nil
        }
        return recognizer
    }

    private static func normalizeForEchoCheck(_ s: String) -> String {
        var out = s.lowercased()
            // Strip Arabic tashkeel / harakat & tatweel so STT variants match the spoken text cleanly.
            .replacingOccurrences(of: "[\\u{064B}-\\u{065F}\\u{0670}\\u{0640}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[أإآٱ]", with: "ا", options: .regularExpression)
            .replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "ى", with: "ي")
            .replacingOccurrences(of: "[\\p{P}\\p{S}]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Collapse repeated spaces just in case.
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out
    }

    nonisolated private static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}

// MARK: - Shared Single-Engine Audio I/O (Hardware AEC + Exact Buffer Drain)

/// Uses a single `AVAudioEngine` for both Phonon 24 kHz playback and microphone capture
/// so Apple's hardware Acoustic Echo Cancellation (`.voiceChat` + Voice Processing IO)
/// stays active and never tears down playback when the microphone opens.
private final class SharedVoiceAudioIO: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let phononFormat = AVAudioFormat(standardFormatWithSampleRate: Phonon.sampleRate, channels: 1)!
    private let lock = NSLock()

    private var currentUtteranceID: UInt64 = 0
    private var pendingBuffers = 0
    private var streamEnded = false
    private var micTapInstalled = false
    private var attached = false
    private var voiceProcessingEnabled = false
    private var sessionConfiguredVoiceChat: Bool?

    var onPlaybackDrained: (@Sendable (UInt64) -> Void)?
    var onLevel: (@Sendable (Double) -> Void)?

    func prepareSession(voiceChat: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if sessionConfiguredVoiceChat != voiceChat {
            if voiceChat {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            } else {
                try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .duckOthers])
            }
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let hasHeadphones = session.currentRoute.outputs.contains {
                [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio].contains($0.portType)
            }
            if !hasHeadphones {
                try? session.overrideOutputAudioPort(.speaker)
            }
            sessionConfiguredVoiceChat = voiceChat
        } else {
            try? session.setActive(true)
        }

        if !attached {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: phononFormat)
            attached = true
        }

        if voiceChat && !voiceProcessingEnabled {
            let wasRunning = engine.isRunning
            if wasRunning { engine.stop() }
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                voiceProcessingEnabled = true
            } catch {
                voiceProcessingEnabled = false
            }
        }

        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if voiceChat {
            let hasHeadphones = session.currentRoute.outputs.contains {
                [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio].contains($0.portType)
            }
            if !hasHeadphones {
                try? session.overrideOutputAudioPort(.speaker)
            }
        }
    }

    func beginPlayback(utteranceID: UInt64) throws {
        lock.lock()
        currentUtteranceID = utteranceID
        pendingBuffers = 0
        streamEnded = false
        lock.unlock()

        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        playerNode.stop()
        playerNode.play()
    }

    func enqueue(_ samples: [Float], utteranceID: UInt64) {
        guard !samples.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: phononFormat, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }

        let level = Self.rmsLevel(of: buf)
        onLevel?(level)

        lock.lock()
        guard currentUtteranceID == utteranceID else {
            lock.unlock()
            return
        }
        pendingBuffers += 1
        lock.unlock()

        playerNode.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            guard self.currentUtteranceID == utteranceID else {
                self.lock.unlock()
                return
            }
            self.pendingBuffers = max(0, self.pendingBuffers - 1)
            let done = self.streamEnded && self.pendingBuffers == 0
            self.lock.unlock()
            if done {
                self.onPlaybackDrained?(utteranceID)
            }
        }
    }

    func markStreamEnded(utteranceID: UInt64) {
        lock.lock()
        guard currentUtteranceID == utteranceID else {
            lock.unlock()
            return
        }
        streamEnded = true
        let done = pendingBuffers == 0
        lock.unlock()
        if done {
            onPlaybackDrained?(utteranceID)
        }
    }

    func stopPlayback() {
        lock.lock()
        currentUtteranceID &+= 1
        pendingBuffers = 0
        streamEnded = false
        lock.unlock()
        if attached {
            playerNode.stop()
        }
    }

    func startMicTap(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        stopMicTap()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SimpleError(L("الميكروفون غير متاح حالياً.", "Microphone is currently unavailable."))
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            onBuffer(buffer)
            if let self {
                self.onLevel?(Self.rmsLevel(of: buffer))
            }
        }
        micTapInstalled = true
    }

    func stopMicTap() {
        guard micTapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        micTapInstalled = false
    }

    static func rmsLevel(of buffer: AVAudioPCMBuffer) -> Double {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<n {
            let v = channel[i]
            sum += v * v
        }
        let rms = sqrt(sum / Float(n))
        return min(1.0, Double(rms) * 4.5)
    }
}

private final class RecognitionSession: @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?

    init(recognizer: SFSpeechRecognizer) throws {
        self.recognizer = recognizer
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
    }

    func start(handler: @escaping @Sendable (String?, Bool, Error?) -> Void) {
        task = recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal == true, error)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }

    func stop() {
        request.endAudio()
        task?.cancel()
        task = nil
    }
}

private final class SpeechWatcher: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let done: @MainActor (AVSpeechUtterance) -> Void
    init(_ done: @escaping @MainActor (AVSpeechUtterance) -> Void) { self.done = done }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let ref = UncheckedSendableRef(utterance)
        Task { @MainActor in self.done(ref.value) }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {}
}

private struct UncheckedSendableRef<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Voice Mode Sheet (DuoLM Brand Colors, Hands-Free + Real Barge-In)

struct VoiceModeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var showsVoices = false

    private var stateLabel: String {
        if app.voice.isListening { return L("أسمعك الآن…", "Listening…") }
        if app.isWorking { return L("أفكّر في الإجابة…", "Thinking…") }
        if app.voice.isSpeaking { return L("يتحدث الآن — قاطعني بأي وقت", "Speaking — interrupt anytime") }
        return L("اضغط الدائرة للتحدث", "Tap the orb to speak")
    }

    private var orbColor: Color {
        if app.voice.isListening { return Color.duoGreen }
        if app.voice.isSpeaking { return Color.duoRed }
        if app.isWorking { return Color.duoRed.opacity(0.85) }
        return Color.ink
    }

    private var isActive: Bool {
        app.voice.isListening || app.voice.isSpeaking || app.isWorking
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()
                TimelineView(.animation(paused: !isActive)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let amp = max(0.03, app.voice.audioLevel)
                    let pulse = isActive ? (1.0 + 0.14 * amp + 0.03 * sin(t * 4.5)) : 1.0
                    ZStack {
                        ForEach(0..<3, id: \.self) { ring in
                            let phase = t * 2.4 + Double(ring) * 1.05
                            let s = isActive ? (1.0 + (0.14 + amp * 0.35) * (0.5 + 0.5 * sin(phase))) : (1.0 + Double(ring) * 0.08)
                            Circle()
                                .stroke(orbColor.opacity(isActive ? 0.42 / Double(ring + 1) : 0.14), lineWidth: 2)
                                .frame(width: 190, height: 190)
                                .scaleEffect(s)
                        }
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [.white.opacity(0.95), orbColor.opacity(0.92), orbColor.opacity(0.45)],
                                    center: .topLeading,
                                    startRadius: 12,
                                    endRadius: 130
                                )
                            )
                            .frame(width: 170, height: 170)
                            .scaleEffect(pulse)
                            .shadow(color: orbColor.opacity(0.45), radius: isActive ? (26 + amp * 26) : 16)
                    }
                    .contentShape(Circle())
                    .onTapGesture { handleOrbTap() }
                }
                VStack(spacing: 10) {
                    if app.voice.phononLoading {
                        ProgressView()
                            .tint(Color.duoRed)
                            .scaleEffect(1.2)
                    } else {
                        Text(stateLabel)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.ink)
                    }
                    if app.voice.phononStatus.contains("error") {
                        Text(app.voice.phononStatus)
                            .font(.caption2)
                            .foregroundStyle(Color.duoRed)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    if !app.voice.heard.isEmpty {
                        Text(app.voice.heard).font(.callout).foregroundStyle(Color.quiet)
                            .multilineTextAlignment(.center).padding(.horizontal, 28).lineLimit(3)
                    } else if !app.liveText.isEmpty {
                        Text(app.liveText).font(.callout).foregroundStyle(Color.quiet)
                            .multilineTextAlignment(.center).padding(.horizontal, 28).lineLimit(3)
                    }
                }
                Spacer()
                HStack(spacing: 24) {
                    Button { showsVoices = true } label: {
                        Image(systemName: "person.wave.2")
                            .font(.title3).frame(width: 56, height: 56)
                            .background(Color.panel, in: Circle()).foregroundStyle(Color.ink)
                    }
                    Button { handleOrbTap() } label: {
                        Image(systemName: app.voice.isListening ? "waveform" : (app.voice.isSpeaking || app.isWorking ? "stop.fill" : "mic.fill"))
                            .font(.title2.weight(.semibold)).frame(width: 68, height: 68)
                            .background(isActive ? Color.duoRed : Color.ink, in: Circle())
                            .foregroundStyle(isActive ? .white : Color.ground)
                    }
                    Button {
                        app.voice.handsFreeMode = false
                        app.voice.stopListening()
                        app.voice.stopSpeaking()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold)).frame(width: 56, height: 56)
                            .background(Color.panel, in: Circle()).foregroundStyle(Color.ink)
                    }
                }
                .padding(.bottom, 30)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.ground.ignoresSafeArea())
            .navigationTitle(L("الوضع الصوتي", "Voice Mode"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                app.isVoiceModeActive = true
                app.voice.handsFreeMode = true

                // Runs ONLY after the last real PCM audio buffer has finished playing through the speaker.
                app.voice.onSpeechFinished = { [weak app] in
                    guard let app, app.isVoiceModeActive, !app.isWorking, !app.voice.isListening, !app.voice.isSpeaking else { return }
                    Task {
                        // Brief natural pause before opening the mic again.
                        try? await Task.sleep(for: .milliseconds(280))
                        guard app.isVoiceModeActive, !app.isWorking, !app.voice.isSpeaking, !app.voice.isListening else { return }
                        app.voice.playStartListeningChime()
                        try? await Task.sleep(for: .milliseconds(220))
                        guard app.isVoiceModeActive, !app.isWorking, !app.voice.isSpeaking, !app.voice.isListening else { return }
                        await app.voice.listen { spoken in app.send(spoken) }
                    }
                }

                // True barge-in: user spoke over DuoLM (echo-cancelled + anti-echo word guard).
                app.voice.onBargeIn = { [weak app] earlyTranscript in
                    guard let app, app.isVoiceModeActive else { return }
                    app.stop()
                    Task {
                        await app.voice.listen(initialText: earlyTranscript) { spoken in app.send(spoken) }
                    }
                }

                Task {
                    await app.voice.ensurePhononLoaded()
                    if app.isVoiceModeActive, !app.voice.isListening, !app.voice.isSpeaking, !app.isWorking {
                        app.voice.playStartListeningChime()
                        try? await Task.sleep(for: .milliseconds(220))
                        guard app.isVoiceModeActive, !app.isWorking, !app.voice.isSpeaking, !app.voice.isListening else { return }
                        await app.voice.listen { spoken in app.send(spoken) }
                    }
                }
            }
            .onDisappear {
                app.isVoiceModeActive = false
                app.voice.handsFreeMode = false
                app.voice.onSpeechFinished = nil
                app.voice.onBargeIn = nil
                app.voice.stopListening()
                app.voice.stopSpeaking()
            }
            .sheet(isPresented: $showsVoices) { VoicePickerSheet() }
        }
    }

    private func handleOrbTap() {
        if app.voice.isListening {
            app.voice.stopListening()
        } else if app.voice.isSpeaking || app.isWorking {
            // Instant manual barge-in: silence reply, cancel generation, and listen right away.
            app.voice.stopSpeaking()
            app.stop()
            Task {
                await app.voice.listen { spoken in app.send(spoken) }
            }
        } else {
            app.voice.playStartListeningChime()
            Task { await app.voice.listen { spoken in app.send(spoken) } }
        }
    }
}

private struct VoicePickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let voices = Voice.availableVoices

    var body: some View {
        NavigationStack {
            List {
                Section("Phonon 40m Arabic (Neural Engine)") {
                    if app.voice.phononLoading {
                        HStack(spacing: 10) {
                            ProgressView().tint(Color.duoRed)
                            Text(L("جاري التحميل…", "Loading…")).font(.caption).foregroundStyle(Color.quiet)
                        }
                    } else if app.voice.phononStatus.contains("error") {
                        Text(app.voice.phononStatus).font(.caption).foregroundStyle(Color.duoRed)
                    }
                    Button {
                        app.settings.preferredVoiceID = "phonon:default"
                        app.voice.speak("أهلاً بك يا مؤيد، أنا أتكلم الآن بنموذج فنون العربي مئة بالمئة بدون إنترنت.", voiceID: "phonon:default", isFiller: true)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Phonon Default (Arabic)").foregroundStyle(Color.ink)
                                Text("sachinbaria/phonon-40m-ar • CC BY-NC 4.0 • ANE").font(.caption2).foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            if app.settings.preferredVoiceID.isEmpty || app.settings.preferredVoiceID.hasPrefix("phonon:") {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.duoGreen)
                            }
                            Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(Color.ink)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Section(L("أصوات النظام (معاينة فورية)", "System Voices (Live Preview)")) {
                    ForEach(voices, id: \.identifier) { voice in
                        HStack {
                            Button {
                                app.settings.preferredVoiceID = voice.identifier
                                app.voice.previewVoice(voice)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(voice.name).foregroundStyle(Color.ink)
                                    Text(voice.language).font(.caption).foregroundStyle(Color.quiet)
                                }
                            }
                            Spacer()
                            if app.settings.preferredVoiceID == voice.identifier {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.duoGreen)
                            }
                            Button { app.voice.previewVoice(voice) } label: {
                                Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(Color.ink)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle(L("اختر الصوت", "Choose Voice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("تم", "Done")) { dismiss() } } }
        }
    }
}
