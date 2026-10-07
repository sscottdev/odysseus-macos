import AVFoundation
import Observation
import Speech
import SwiftUI

/// Voice input (web: voiceRecorder.js). The web records and transcribes on the
/// server or with the Web Speech API; natively SFSpeechRecognizer transcribes
/// live, on device when the language supports it.
@MainActor @Observable
final class VoiceInput {
    static let shared = VoiceInput()
    private(set) var recording = false
    private(set) var transcript = ""
    var error: String?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    func start() async {
        error = nil
        // TCC aborts the process on a request without a usage string; a bare
        // swift-build binary has no Info.plist, so it can't ask at all.
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            error = "Dictation needs the packaged app (scripts/macos/build-app.sh)."; return
        }
        let auth = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard auth == .authorized else { error = "Speech recognition access denied. Check System Settings › Privacy."; return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { error = "Microphone access denied. Check System Settings › Privacy."; return }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { error = "Speech recognition unavailable."; return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buf, _ in req.append(buf) }
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            self.error = "Microphone error: \(error.localizedDescription)"
            return
        }
        transcript = ""
        request = req
        recording = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, _ in
            let text = result?.bestTranscription.formattedString
            Task { @MainActor in if let text { self?.transcript = text } }
        }
    }

    /// Stops and returns the final transcript ("" when nothing was heard).
    func stop() async -> String {
        guard recording else { return "" }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        try? await Task.sleep(for: .milliseconds(400))  // let the last partial land
        task?.cancel()
        task = nil
        request = nil
        recording = false
        return transcript
    }
}

/// Read aloud (web: tts-ai.js) with AVSpeechSynthesizer instead of server TTS.
@MainActor @Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private(set) var speaking: String?
    @ObservationIgnored private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle(_ text: String) {
        if speaking != nil {
            synth.stopSpeaking(at: .immediate)
            if speaking == text { speaking = nil; return }
        }
        speaking = text
        synth.speak(AVSpeechUtterance(string: Self.plain(text)))
    }

    /// Strips thinking, code and markdown syntax (tts-ai.js:71-96).
    static func plain(_ s: String) -> String {
        var t = ThinkSplit.split(s).reply
        for (pattern, template) in [(#"```[\s\S]*?(```|\z)"#, ""), (#"`([^`]*)`"#, "$1"), (#"(?m)^#{1,6}\s*"#, ""),
                                    (#"\*\*([^*]+)\*\*"#, "$1"), (#"\*([^*]+)\*"#, "$1"), (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
                                    (#"\n{3,}"#, "\n\n")] {
            t = t.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return t
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.speaking = nil } }
    }
}

struct SpeakButton: View {
    let text: String

    var body: some View {
        let on = Speaker.shared.speaking == text
        FooterIcon(symbol: on ? "stop.fill" : "speaker.wave.2", label: on ? "Stop" : "Read aloud") {
            Speaker.shared.toggle(text)
        }
    }
}
