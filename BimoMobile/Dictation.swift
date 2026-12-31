import AVFoundation
import Speech
import SwiftUI

/// Turns speech into text for the message field. Nothing is sent to Bimo until the user taps Send.
@Observable
final class Dictation {
    private(set) var isListening = false
    var problem: String?
    /// The user keeps the button pressed: a pause does not end it.
    @ObservationIgnored var isHeld = false
    /// The iPhone has speech recognition for the user's language or English.
    var isAvailable: Bool { recognizer != nil }

    @ObservationIgnored private let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var sound = Sound()
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var ending: Task<Void, Never>?
    @ObservationIgnored private var onText: (String) -> Void = { _ in }
    @ObservationIgnored private var heard = false
    /// Results of an earlier recording must not get into a new one.
    @ObservationIgnored private var round = 0
    /// iOS says it can do it on the iPhone, and then refuses when the user has turned off Dictation.
    private static var worksOnDevice = true

    /// Calls `onText` with everything said so far, again and again.
    func start(_ onText: @escaping (String) -> Void) {
        guard !isListening else { return }
        cancel()
        isListening = true
        let round = round
        self.onText = onText
        Task {
            guard await Self.maySpeak(), await Self.mayRecord() else {
                cancel()
                problem = "Allow the microphone and speech recognition for Bimo in the iPhone's Settings, Apps, Bimo."
                return
            }
            // Stopped again while iOS was asking.
            guard isListening, self.round == round else { return }
            do {
                sound = Sound()
                try record()
                try recognise(round)
                finishLater(10, round)
            } catch {
                cancel()
                problem = "Speaking did not work: \(error.localizedDescription)"
            }
        }
    }

    /// Ends the recording. The last words may still arrive in the next moments.
    func finish() {
        guard isListening else { return }
        isListening = false
        isHeld = false
        ending?.cancel()
        stopRecording()
        sound.end()
        guard task != nil else { cancel(); return }
        let round = round
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.round == round else { return }
            self.cancel()
        }
    }

    /// Ends at once; nothing more is added to the text.
    func cancel() {
        round += 1
        isListening = false
        isHeld = false
        heard = false
        ending?.cancel()
        stopRecording()
        sound.end()
        task?.cancel()
        task = nil
        onText = { _ in }
    }

    private func record() throws {
        #if DEBUG
        if Self.playInstead(into: sound) { return }
        #endif
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        let engine = AVAudioEngine()
        guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { throw Problem(errorDescription: "No microphone was found.") }
        Self.connect(engine.inputNode, to: sound)
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func stopRecording() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func recognise(_ round: Int) throws {
        guard let recognizer, recognizer.isAvailable else { throw Problem(errorDescription: "Speech recognition is not available right now. Check the internet connection.") }
        let onDevice = recognizer.supportsOnDeviceRecognition && Self.worksOnDevice
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // Stays on the iPhone where that is possible; otherwise Apple's servers do it.
        request.requiresOnDeviceRecognition = onDevice
        task = Self.recognise(request, with: recognizer) { [weak self] text, isFinal, error in
            guard let self, self.round == round else { return }
            if let text, !text.isEmpty {
                self.heard = true
                self.onText(text)
                if self.isListening { self.finishLater(4, round) }
            }
            #if DEBUG
            if Self.recording != nil, let error { print("BIMO   on device \(onDevice): \(error)") }
            #endif
            if let error { self.failed(error, onDevice: onDevice, round) } else if isFinal { self.cancel() }
        }
        // Also what was said before, when this is the second try.
        sound.send(to: request)
    }

    private func failed(_ error: String, onDevice: Bool, _ round: Int) {
        if onDevice, !heard {
            Self.worksOnDevice = false
            do { try recognise(round); return } catch { cancel(); problem = error.localizedDescription; return }
        }
        let nothing = !heard
        cancel()
        if nothing { problem = "I didn't get that. \(error)" }
    }

    /// Ends by itself after a pause.
    private func finishLater(_ seconds: Double, _ round: Int) {
        ending?.cancel()
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.round == round, !self.isHeld else { return }
            self.finish()
        }
    }

    private struct Problem: LocalizedError { let errorDescription: String? }

    // MARK: Called by iOS on its own threads

    /// What the microphone hears. Keeps it, so that a second recognition can start from the beginning.
    nonisolated final class Sound: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [AVAudioPCMBuffer] = []
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var ended = false

        func add(_ buffer: AVAudioPCMBuffer) {
            lock.withLock {
                guard !ended else { return }
                kept.append(buffer)
                request?.append(buffer)
            }
        }

        func send(to new: SFSpeechAudioBufferRecognitionRequest) {
            lock.withLock {
                request = new
                kept.forEach { new.append($0) }
                if ended { new.endAudio() }
            }
        }

        func end() {
            lock.withLock {
                guard !ended else { return }
                ended = true
                request?.endAudio()
            }
        }
    }

    private nonisolated static func connect(_ node: AVAudioInputNode, to sound: Sound) {
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { @Sendable buffer, _ in
            // The buffer is used again by iOS after this call.
            if let copy = buffer.copy() as? AVAudioPCMBuffer { sound.add(copy) }
        }
    }

    private nonisolated static func recognise(_ request: SFSpeechRecognitionRequest, with recognizer: SFSpeechRecognizer,
                                              _ result: @escaping @MainActor @Sendable (String?, Bool, String?) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { @Sendable found, error in
            let text = found?.bestTranscription.formattedString, isFinal = found?.isFinal == true, why = error?.localizedDescription
            Task { @MainActor in result(text, isFinal, why) }
        }
    }

    private nonisolated static func maySpeak() async -> Bool {
        await withCheckedContinuation { answer in SFSpeechRecognizer.requestAuthorization { @Sendable in answer.resume(returning: $0 == .authorized) } }
    }

    private nonisolated static func mayRecord() async -> Bool { await AVAudioApplication.requestRecordPermission() }
}

#if DEBUG
extension Dictation {
    /// `BIMO_SPEECH=file.wav` (in the app's Documents) is heard instead of the microphone, at normal speed.
    private static var recording: URL? { ProcessInfo.processInfo.environment["BIMO_SPEECH"].map { URL.documentsDirectory.appendingPathComponent($0) } }

    fileprivate static func playInstead(into sound: Sound) -> Bool {
        guard let recording, let file = try? AVAudioFile(forReading: recording) else { return false }
        Task {
            while let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600), (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 {
                sound.add(buffer)
                try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
            }
        }
        return true
    }

    /// Prints how the recording is understood: once ending by itself after the pause, once "released" right after the last word.
    static func checkIfRequested() async {
        guard let recording else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        // Started from the Mac with nobody at the iPhone, the app is soon in the background.
        _ = UIApplication.shared.beginBackgroundTask()
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: recording) } catch { print("BIMO can't read the recording: \(error)"); exit(1) }
        print("BIMO recording: \(file.length) at \(file.processingFormat)")
        let length = Double(file.length) / file.processingFormat.sampleRate
        for released in [false, true] {
            let dictation = Dictation(), start = Date.now
            var text = "", first: Double?
            dictation.isHeld = released
            dictation.start { print("BIMO   \(String(format: "%.1f", Date.now.timeIntervalSince(start))) \($0)"); text = $0; if first == nil { first = Date.now.timeIntervalSince(start) } }
            dictation.isHeld = released
            if released { try? await Task.sleep(for: .seconds(length + 0.1)); dictation.finish() }
            while dictation.isListening, Date.now.timeIntervalSince(start) < 20 { try? await Task.sleep(for: .milliseconds(50)) }
            let listened = Date.now.timeIntervalSince(start)
            try? await Task.sleep(for: .seconds(5.2))
            print("BIMO \(released ? "held" : "tapped"): “\(text)”, first words after \(first.map { String(format: "%.1f", $0) } ?? "-") s, listened \(String(format: "%.1f", listened)) of \(String(format: "%.1f", length)) s, problem: \(dictation.problem ?? "none")")
        }
        try? FileManager.default.removeItem(at: recording)
        print("BIMO done")
        exit(0)
    }
}
#endif

/// Where the user writes or speaks to Bimo.
struct Composer: View {
    let placeholder: String
    /// A suggested text, taken over into the field.
    var idea: Binding<String?> = .constant(nil)
    let send: (String) -> Void
    @State private var draft = ""
    @State private var dictation = Dictation()
    /// When the microphone was pressed, and whether it was already listening.
    @State private var pressed: (at: Date, wasListening: Bool)?
    @FocusState private var typing: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(dictation.isListening ? pressed == nil ? "Listening… tap to stop" : "Listening…" : placeholder, text: $draft, axis: .vertical).lineLimit(1...6).focused($typing).padding(.vertical, 9)
            if dictation.isAvailable {
                Image(systemName: dictation.isListening ? "waveform.circle.fill" : "mic").font(.system(size: dictation.isListening ? 32 : 21))
                    .symbolEffect(.variableColor.iterative, isActive: dictation.isListening)
                    .foregroundStyle(dictation.isListening ? Look.red : .secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in press() }.onEnded { _ in release() })
                    .accessibilityElement().accessibilityAddTraits(.isButton)
                    .accessibilityLabel(dictation.isListening ? "Stop listening" : "Speak")
                    .accessibilityAction { if dictation.isListening { dictation.finish() } else { speak() } }
            }
            Button {
                dictation.cancel()
                send(draft)
                draft = ""
                typing = false
            } label: { Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(.white).frame(width: 36, height: 36).background(Look.accent, in: Circle()).frame(width: 40, height: 44) }
                .disabled(isEmpty).opacity(isEmpty ? 0.4 : 1).animation(.default, value: isEmpty).accessibilityLabel("Send to Bimo")
        }
        .buttonStyle(.plain)
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 4)
        .background(Look.card, in: Look.rounded(22))
        .overlay(Look.rounded(22).strokeBorder(dictation.isListening ? AnyShapeStyle(Look.red.opacity(0.7)) : AnyShapeStyle(typing ? Look.tint : Look.edge)))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .padding(.horizontal, 14).padding(.bottom, 8)
        .sensoryFeedback(.selection, trigger: dictation.isListening)
        .onChange(of: typing) { _, now in if now { dictation.cancel() } }
        .onDisappear { dictation.cancel(); pressed = nil }
        .onChange(of: idea.wrappedValue) { _, text in
            guard let text else { return }
            dictation.cancel()
            draft = text
            typing = true
            idea.wrappedValue = nil
        }
        .onChange(of: phase) { _, now in if now == .background { dictation.cancel(); pressed = nil } }
        .alert("Speaking", isPresented: Binding(get: { dictation.problem != nil }, set: { if !$0 { dictation.problem = nil } })) { Button("OK") {} } message: { Text(dictation.problem ?? "") }
    }

    /// A short tap starts, and another one ends it. Holding listens until the button is let go.
    private func press() {
        guard pressed == nil else { return }
        pressed = (.now, dictation.isListening)
        if !dictation.isListening { speak() }
        dictation.isHeld = true
    }

    private func release() {
        guard let pressed else { return }
        self.pressed = nil
        dictation.isHeld = false
        if pressed.wasListening || Date.now.timeIntervalSince(pressed.at) > 0.6 { dictation.finish() }
    }

    private func speak() {
        typing = false
        // What was typed before stays in front.
        let before = draft.isEmpty || draft.hasSuffix(" ") ? draft : draft + " "
        dictation.start { draft = before + $0 }
    }

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
