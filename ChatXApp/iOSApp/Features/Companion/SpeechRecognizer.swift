import Foundation
import Speech
import AVFoundation
import Observation
import ChatXAudio

/// Apple Speech Framework wrapper — continuous listening mode.
/// IMPORTANT: This class is intentionally NOT @MainActor. Apple's SFSpeechRecognizer and
/// AVAudioEngine use internal libdispatch queues that assert against running on the main
/// queue. UI-bound state updates are dispatched to MainActor explicitly.
@Observable
final class SpeechRecognizer: @unchecked Sendable {

    // MARK: Public state (read on main, written via MainActor.run)

    var transcript: String = ""
    var isListening: Bool = false
    var isAvailable: Bool = false
    var errorMessage: String?

    /// True while TTS is playing. The mic STAYS OPEN during playback — AEC
    /// removes the companion's voice from the mic feed and `looksLikeEcho`
    /// drops whatever leaks past it. This flag only drives barge-in and echo
    /// filtering, never mic shutdown.
    var isTTSPlaying: Bool = false {
        didSet {
            if isTTSPlaying {
                bargeFiredDuringTTS = false
                echoGuardUntil = nil
            } else if oldValue {
                // Playback just ended. Her voice is still travelling through
                // the mic pipeline, so keep filtering against her line for a
                // moment — then stop, so a short user reply that happens to
                // repeat her words isn't mistaken for echo forever.
                echoGuardUntil = Date().addingTimeInterval(echoGuardTail)
            }
        }
    }

    /// The text TTS is currently speaking — used to reject echo leakage
    /// (mic transcript that is just the companion hearing herself).
    var currentSpokenText: String?

    /// How long after playback ends echo filtering stays armed.
    private let echoGuardTail: TimeInterval = 2.5
    private var echoGuardUntil: Date?

    /// Call/Live mode: recognition auto-restarts whenever a task ends so the
    /// mic is effectively always on. Chat-screen dictation leaves this off.
    var continuousMode: Bool = false

    private var bargeFiredDuringTTS = false

    /// Called when user finishes speaking (silence detected). Invoked on main queue.
    var onUtteranceComplete: ((String) -> Void)?

    /// Called when real user speech is detected during TTS playback.
    /// Use this to interrupt TTS without waiting for a full utterance.
    var onBargeIn: (() -> Void)?

    // MARK: Private state

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    /// Thread-safe holder the (installed-once) mic tap reads on the audio
    /// render thread — lets recognition requests swap without touching the
    /// engine. Rebuilding the engine per utterance re-initialized the voice
    /// processing unit, and iOS ducks all output 1-2s while it converges —
    /// that was the "first seconds of TTS are quiet" bug (owner 2026-07-17).
    private final class RequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _current: SFSpeechAudioBufferRecognitionRequest?
        var current: SFSpeechAudioBufferRecognitionRequest? {
            get { lock.lock(); defer { lock.unlock() }; return _current }
            set { lock.lock(); defer { lock.unlock() }; _current = newValue }
        }
    }
    private let requestBox = RequestBox()
    /// Follows the device language (was hardcoded zh-CN, which broke speech
    /// input for every non-Chinese user). Falls back to en-US when the
    /// device locale has no recognizer.
    private let speechRecognizer: SFSpeechRecognizer? = {
        if let preferred = Locale.preferredLanguages.first,
           let recognizer = SFSpeechRecognizer(locale: Locale(identifier: preferred)) {
            return recognizer
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }()
    private var silenceTimer: DispatchWorkItem?
    private var permissionsGranted = false
    private let listeningPermission = ListeningPermissionGate()

    /// Dedicated background queue for all SF/AVFoundation operations.
    private let recognizerQueue = DispatchQueue(label: "chatx.speech.recognizer", qos: .userInitiated)

    private let silenceThreshold: TimeInterval = 1.5

    // MARK: - Permissions

    func requestPermissions() async -> Bool {
        guard speechRecognizer != nil, SFSpeechRecognizer.authorizationStatus() != .restricted else {
            await setAvailable(false)
            return false
        }

        let speechStatus = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else {
            await setError(String(localized: "Speech recognition permission not granted"))
            await setAvailable(false)
            return false
        }

        let micStatus = await AVAudioApplication.requestRecordPermission()
        guard micStatus else {
            await setError(String(localized: "Microphone permission not granted"))
            await setAvailable(false)
            return false
        }

        permissionsGranted = true
        await setAvailable(true)
        return true
    }

    // MARK: - Public API (called from main thread, hops to background queue)

    func setListeningEnabled(_ enabled: Bool) {
        listeningPermission.setEnabled(enabled)
        guard !enabled else { return }
        stopListening()
        stopBargeInMonitor()
    }

    func startListening() {
        guard listeningPermission.isEnabled else { return }
        recognizerQueue.async { [weak self] in
            self?._startListening()
        }
    }

    func stopListening() {
        recognizerQueue.async { [weak self] in
            self?._stopListening()
        }
    }

    func pauseListening() {
        recognizerQueue.async { [weak self] in
            self?._stopListening()
        }
    }

    func resumeListening() {
        guard listeningPermission.isEnabled else { return }
        recognizerQueue.async { [weak self] in
            guard let self, self.permissionsGranted, self.listeningPermission.isEnabled else { return }
            self._startListening()
        }
    }

    // MARK: - Background queue impl

    private func _startListening() {
        dispatchPrecondition(condition: .onQueue(recognizerQueue))

        guard permissionsGranted else { return }
        guard listeningPermission.isEnabled else { return }
        guard let speechRecognizer, speechRecognizer.isAvailable else {
            Task { @MainActor in self.errorMessage = String(localized: "Speech recognition unavailable") }
            return
        }

        // Already actively recognizing
        if recognitionTask != nil { return }

        // A dead engine (route change, interruption) must be rebuilt.
        if let engine = audioEngine, !engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            audioEngine = nil
        }

        // Persistent engine: built ONCE per session and reused across
        // utterances. Recreating it re-initializes the voice-processing
        // unit, and iOS ducks all app output for 1-2s while AEC converges —
        // the "first seconds of every reply are quiet" bug.
        if audioEngine == nil {
            do {
                try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
            } catch {
                Task { @MainActor in self.errorMessage = String(localized: "Audio session activation failed") }
                return
            }

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            // 启用 voice processing —— AEC 全程生效。
            do {
                try inputNode.setVoiceProcessingEnabled(true)
            } catch {
                print("[STT] setVoiceProcessingEnabled failed: \(error)")
            }
            let recordingFormat = inputNode.outputFormat(forBus: 0)

            guard recordingFormat.sampleRate > 0 else {
                Task { @MainActor in
                    self.errorMessage = String(localized: "No microphone available")
                    self.isAvailable = false
                }
                return
            }

            // Tap installed once; it forwards to whatever request is
            // current, so requests can swap without touching the engine.
            let box = requestBox
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
                // Audio render thread: only touches the lock-guarded box.
                box.current?.append(buffer)
            }

            do {
                engine.prepare()
                try engine.start()
                audioEngine = engine
            } catch {
                engine.inputNode.removeTap(onBus: 0)
                Task { @MainActor in
                    self.errorMessage = String(localized: "Recording failed to start: \(error.localizedDescription)")
                    self.isListening = false
                }
                return
            }
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        requestBox.current = request

        // Recognition task — callback runs on an internal Speech queue
        let task = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            // Hop to our recognizer queue for state mutation
            self.recognizerQueue.async {
                if let result {
                    let text = result.bestTranscription.formattedString
                    Task { @MainActor in
                        self.transcript = text
                        self.evaluateBargeIn(with: text)
                    }
                    self.scheduleSilenceTimeout()
                }
                if error != nil {
                    // Recognition ended — swap in a fresh task (engine kept
                    // alive). In continuous (call) mode, restart so the mic
                    // is never left dead.
                    self._stopListening(keepEngine: true)
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [weak self] in
                        guard let self, self.continuousMode, self.listeningPermission.isEnabled else { return }
                        self.startListening()
                    }
                }
            }
        }

        recognitionRequest = request
        recognitionTask = task
        Task { @MainActor in self.isListening = true }
    }

    private func _stopListening(keepEngine: Bool = false) {
        dispatchPrecondition(condition: .onQueue(recognizerQueue))

        silenceTimer?.cancel()
        silenceTimer = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        requestBox.current = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil

        if !keepEngine {
            if let engine = audioEngine {
                if engine.isRunning {
                    engine.stop()
                }
                engine.inputNode.removeTap(onBus: 0)
            }
            audioEngine = nil
        }

        Task { @MainActor in self.isListening = false }
    }

    private func scheduleSilenceTimeout() {
        silenceTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.recognizerQueue.async { self._handleSilence() }
        }
        silenceTimer = work
        DispatchQueue.global().asyncAfter(deadline: .now() + silenceThreshold, execute: work)
    }

    private func _handleSilence() {
        dispatchPrecondition(condition: .onQueue(recognizerQueue))

        // Utterance boundary: only the recognition task restarts — the
        // engine (and its converged AEC) stays hot.
        _stopListening(keepEngine: true)

        Task { @MainActor in
            guard self.listeningPermission.isEnabled else {
                self.transcript = ""
                return
            }
            let trimmed = self.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                self.transcript = ""
                if self.looksLikeEcho(trimmed) {
                    // Discard: it's her own voice leaking past AEC.
                } else {
                    // Accepting an utterance and stopping playback are the same
                    // decision — never deliver the user's words while she keeps
                    // talking underneath them.
                    if self.isTTSPlaying, !self.bargeFiredDuringTTS {
                        self.bargeFiredDuringTTS = true
                        self.onBargeIn?()
                    }
                    self.onUtteranceComplete?(trimmed)
                }
            }
            // Mic is always-on: restart unconditionally while enabled — AEC
            // plus the echo-text filter make listening during TTS safe.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard self.listeningPermission.isEnabled else { return }
            self.startListening()
        }
    }

    /// Minimum transcript length before a partial result may interrupt her.
    /// `looksLikeEcho` compares 3-character windows, so at two characters it
    /// cannot form a single window and falls back to a naive substring test —
    /// which garbled echo defeats about half the time. Four characters give it
    /// two windows to work with. Raising this no longer risks swallowing short
    /// real speech: `_handleSilence` fires the same barge-in when it accepts
    /// an utterance, so anything the live check misses still stops her the
    /// moment the user pauses.
    private let bargeMinCharacters = 4

    /// No interruption for this long after her audio actually starts. The
    /// echo canceller needs time to converge on the speaker path, so the
    /// opening moments leak far more of her voice than the rest of the line —
    /// which is why the first sentence misfired far more often than later ones
    /// (owner report 2026-07-27). Same value ChatX uses for its volume monitor.
    private let textBargeStartupDelay: TimeInterval = 0.8
    private var ttsAudioStartedAt: Date?

    /// Called when her audio genuinely begins. `isTTSPlaying` is set seconds
    /// earlier — before synthesis — so it cannot mark the start of playback.
    @MainActor
    func noteTTSAudioStarted() {
        ttsAudioStartedAt = Date()
    }

    /// Real user speech during playback interrupts TTS.
    @MainActor
    private func evaluateBargeIn(with text: String) {
        guard isTTSPlaying, !bargeFiredDuringTTS else { return }
        if let started = ttsAudioStartedAt,
           Date().timeIntervalSince(started) < textBargeStartupDelay { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= bargeMinCharacters, !looksLikeEcho(trimmed) else { return }
        bargeFiredDuringTTS = true
        onBargeIn?()
    }

    /// True when the mic transcript looks like the companion's own spoken
    /// line (echo that slipped past AEC) rather than the user talking.
    ///
    /// Echo reaches the mic distorted, so the recogniser garbles it — a
    /// head/tail substring test misses whenever the mangling lands at the
    /// ends. Instead every 3-character window of the heard text is looked up
    /// in the spoken line: genuine echo overlaps heavily even when parts are
    /// wrong, while real user speech overlaps barely at all.
    @MainActor
    private func looksLikeEcho(_ text: String) -> Bool {
        guard let spoken = currentSpokenText, !spoken.isEmpty else { return false }
        if !isTTSPlaying, let until = echoGuardUntil, Date() > until { return false }
        let normalize: (String) -> String = { s in
            String(s.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation })
        }
        let cleanSpoken = normalize(spoken)
        let cleanHeard = normalize(text)
        guard !cleanHeard.isEmpty else { return true }

        let heard = Array(cleanHeard)
        let windowSize = 3
        guard heard.count >= windowSize else {
            return cleanSpoken.contains(cleanHeard)
        }

        var matched = 0
        var total = 0
        for start in 0...(heard.count - windowSize) {
            total += 1
            if cleanSpoken.contains(String(heard[start..<(start + windowSize)])) {
                matched += 1
            }
        }
        guard total > 0 else { return false }
        return Double(matched) / Double(total) >= 0.5
    }


    // MARK: - State setters (call from background, hop to main)


    // MARK: - Barge-in monitor
    //
    // 策略：纯音量打断 + 启动延迟
    //   - TTS 开播后 800ms 内禁打断（屏蔽开播瞬间的爆音/回声）
    //   - 0.8s 后允许打断：麦克风 RMS 持续超阈值即触发
    //   注：不再用 STT 双重确认，因为 TTS 期间扬声器回声会污染 STT 输入，
    //       导致用户真讲话也很难识别出≥2 个字。

    private var bargeEngine: AVAudioEngine?
    private let bargeRMSThreshold: Float = 0.06        // 30cm 距离也能打断
    private let bargeRequiredHits: Int = 5             // 约 100ms 持续音量
    private let bargeStartupDelay: TimeInterval = 0.8  // 启动后 800ms 内禁打断
    private var bargeHitCount: Int = 0
    private var bargeFired: Bool = false
    private var bargeArmedAt: Date?
    private let bargeQueue = DispatchQueue(label: "chatx.barge.monitor", qos: .userInitiated)

    func startBargeInMonitor() {
        guard listeningPermission.isEnabled else { return }
        bargeQueue.async { [weak self] in self?._startBarge() }
    }

    func stopBargeInMonitor() {
        bargeQueue.async { [weak self] in self?._stopBarge() }
    }

    private func _startBarge() {
        guard listeningPermission.isEnabled else { return }
        bargeHitCount = 0
        bargeFired = false
        bargeArmedAt = Date().addingTimeInterval(bargeStartupDelay)
        guard bargeEngine == nil else { return }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        // 启用 iOS 系统 voice processing（包含 AEC 声学回声消除）。
        // 开启后 inputNode 输出的 buffer 已经把扬声器播放的内容减掉了，
        // 用户实际说话才会有显著音量，回声/外放声不会触发打断。
        do {
            try inputNode.setVoiceProcessingEnabled(true)
        } catch {
            print("[Barge] setVoiceProcessingEnabled failed: \(error)")
        }
        let fmt = inputNode.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { return }

        let bufferSize = AVAudioFrameCount(fmt.sampleRate * 0.020)
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: fmt) { [weak self] buffer, _ in
            guard let self, !self.bargeFired else { return }
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(n))
            self.bargeQueue.async { [weak self] in
                guard let self, !self.bargeFired else { return }
                // 启动延迟内不触发
                if let armedAt = self.bargeArmedAt, Date() < armedAt {
                    self.bargeHitCount = 0  // 同时清零，避免延迟期内攒下的命中跨过门槛
                    return
                }
                if rms >= self.bargeRMSThreshold {
                    self.bargeHitCount += 1
                    if self.bargeHitCount >= self.bargeRequiredHits {
                        self.bargeFired = true
                        Task { @MainActor [weak self] in self?.onBargeIn?() }
                    }
                } else {
                    self.bargeHitCount = 0
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
            bargeEngine = engine
        } catch {
            inputNode.removeTap(onBus: 0)
        }
    }

    private func _stopBarge() {
        if let engine = bargeEngine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        bargeEngine = nil
        bargeHitCount = 0
        bargeFired = false
        bargeArmedAt = nil
    }

    // MARK: - State setters (call from background, hop to main)

    @MainActor
    private func setAvailable(_ value: Bool) {
        self.isAvailable = value
    }

    @MainActor
    private func setError(_ message: String?) {
        self.errorMessage = message
    }
}
