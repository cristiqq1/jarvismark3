import SwiftUI
import AVFoundation
import Speech
import UserNotifications

@MainActor
final class JarvisCore: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = JarvisCore()
    @Published var transcript = ""
    @Published var reply = "Sunt gata."
    @Published var listening = false
    @Published var draft = ""
    @Published var timerEnd: Date?
    @AppStorage("provider") var provider: Provider = .gemini
    @AppStorage("model") var model = Provider.gemini.defaultModel
    @AppStorage("language") var language = "ro-RO"
    @AppStorage("wake") var wakeWord = true
    @AppStorage("silence") var silence = 1.5

    private let engine = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()
    private let router = NeuralRouter()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var silenceTask: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?

    override init() {
        super.init()
        synth.delegate = self
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stopListening() }
        }
    }

    // MARK: Voce
    func toggle() {
        if listening { stopListening() } else { Task { await startListening() } }
    }

    func startListening() async {
        guard await Self.permissions() else { reply = "Permite microfonul și recunoașterea vocală în Settings."; return }
        listening = true
        beginCapture()
    }

    func stopListening() {
        listening = false
        endCapture()
    }

    private nonisolated static func permissions() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    private nonisolated static func tap(_ node: AVAudioInputNode, into request: SFSpeechAudioBufferRecognitionRequest) {
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
    }

    private func beginCapture() {
        endCapture()
        guard listening else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true)
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)), recognizer.isAvailable,
                  engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else {
                throw AIError(errorDescription: "Recunoașterea vocală nu e disponibilă.")
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.request = request
            Self.tap(engine.inputNode, into: request)
            engine.prepare()
            try engine.start()
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let failed = error != nil
                Task { @MainActor in self?.heard(text, failed: failed, from: request) }
            }
        } catch {
            reply = error.localizedDescription
            stopListening()
        }
    }

    private func endCapture() {
        silenceTask?.cancel()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
    }

    private func heard(_ text: String?, failed: Bool, from source: SFSpeechAudioBufferRecognitionRequest) {
        guard source === request else { return }
        if let text {
            transcript = text
            silenceTask?.cancel()
            silenceTask = Task {
                try? await Task.sleep(for: .seconds(silence))
                if !Task.isCancelled { finishUtterance() }
            }
        } else if failed {
            endCapture()
            Task { try? await Task.sleep(for: .seconds(1)); if !synth.isSpeaking { beginCapture() } }
        }
    }

    private func finishUtterance() {
        var command = transcript
        endCapture()
        if wakeWord {
            guard let range = command.range(of: "jarvis", options: .caseInsensitive) else { beginCapture(); return }
            command = String(command[range.upperBound...])
        }
        command = command.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if command.isEmpty { say("Te ascult.") } else { run(command) }
    }

    func say(_ text: String) {
        reply = text
        endCapture()
        synth.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        synth.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if listening && !synth.isSpeaking { beginCapture() } }
    }

    // MARK: Comenzi
    func run(_ command: String) {
        transcript = command
        aiTask?.cancel()
        let c = command.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        if c.contains("lanterna") || c.contains("flashlight") {
            torch(!(c.contains("stinge") || c.contains("opreste") || c.contains("off")))
        } else if c.contains("bateri") || c.contains("battery") {
            battery()
        } else if c.contains("cat e ceasul") || c.contains("ce ora") || c.contains("what time") {
            say(Date.now.formatted(date: .omitted, time: .shortened))
        } else if c.contains("ce data") || c.contains("what date") {
            say(Date.now.formatted(date: .long, time: .omitted))
        } else if let seconds = Self.timerSeconds(c) {
            startTimer(seconds)
        } else if c.hasSuffix("youtube") && (c.contains("deschide") || c.contains("open")) {
            open("youtube://")
        } else {
            aiTask = Task {
                do {
                    let answer = try await router.ask(command, provider: provider, model: model)
                    try Task.checkCancellation()
                    await perform(answer)
                } catch is CancellationError {
                } catch {
                    if !Task.isCancelled { say(error.localizedDescription) }
                }
            }
        }
    }

    static func timerSeconds(_ text: String) -> Int? {
        guard text.contains("timer") || text.contains("cronometru"),
              let match = text.firstMatch(of: #/(\d{1,4})\s*(sec|min|or|hour)/#),
              let value = Int(match.1), value > 0 else { return nil }
        let unit = String(match.2)
        return value * (unit == "sec" ? 1 : unit == "min" ? 60 : 3600)
    }

    private func perform(_ answer: AIReply) async {
        // Linkurile propuse de AI cer mereu confirmare biometrică.
        if answer.biometricRequired == true || answer.intent == "open_url" {
            guard await SecurityVault.authenticate("Confirmă: \(answer.payload ?? answer.intent)") else { say("Anulat."); return }
        }
        say(answer.reply)
        let payload = answer.payload ?? ""
        switch answer.intent {
        case "torch_on": torch(true)
        case "torch_off": torch(false)
        case "battery": battery()
        case "timer": if let s = Int(payload), s > 0 { startTimer(s) }
        case "open_url": open(payload)
        case "search_web":
            var url = URLComponents(string: "https://www.google.com/search")
            url?.queryItems = [URLQueryItem(name: "q", value: payload)]
            open(url?.string ?? "")
        default: break
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { UIApplication.shared.open(url) }
    }

    private func torch(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch,
              (try? device.lockForConfiguration()) != nil else { say("Lanterna nu e disponibilă."); return }
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
        say(on ? "Lanterna este aprinsă." : "Lanterna este stinsă.")
    }

    private func battery() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        say(level < 0 ? "Nivel necunoscut." : "Baterie \(Int(level * 100)) la sută.")
    }

    private func startTimer(_ seconds: Int) {
        timerEnd = .now + Double(seconds)
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
                say("Notificările sunt oprite, nu te pot anunța."); return
            }
            let content = UNMutableNotificationContent()
            content.title = "J.A.R.V.I.S."
            content.body = "Timerul s-a terminat."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(seconds), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: "timer", content: content, trigger: trigger))
        }
        say("Timer pornit.")
    }

    func cancelTimer() {
        timerEnd = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["timer"])
    }
}

