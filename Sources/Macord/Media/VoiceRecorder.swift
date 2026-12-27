import AVFoundation
import AppKit

/// Records a voice message as Opus in an Ogg file, with macOS's own encoder.
final class VoiceRecorder {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("macord-\(UUID().uuidString).ogg")
    private let recorder: AVAudioRecorder
    private var levels: [Float] = []
    private var timer: Timer?

    static func start(_ then: @escaping (VoiceRecorder) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            DispatchQueue.main.async {
                guard ok else { Alert.show("Macord can't use the microphone", "Allow it in System Settings › Privacy & Security › Microphone."); return }
                do { then(try VoiceRecorder()) } catch { Alert.show("Couldn't start recording", error.localizedDescription) }
            }
        }
    }

    init() throws {
        recorder = try AVAudioRecorder(url: file, settings: [AVFormatIDKey: kAudioFormatOpus, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw NSError(domain: "Macord", code: 1, userInfo: [NSLocalizedDescriptionKey: "The microphone isn't available."]) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.recorder.updateMeters()
            self.levels.append(pow(10, self.recorder.averagePower(forChannel: 0) / 30))
        }
    }

    func cancel() { timer?.invalidate(); recorder.stop(); try? FileManager.default.removeItem(at: file) }

    /// Calls back with the file, its length in seconds and the waveform Discord wants (at most 256 bytes, base64).
    func finish(_ then: (URL?, Double, String) -> Void) {
        timer?.invalidate()
        let seconds = recorder.currentTime
        recorder.stop()
        guard seconds > 0.4 else { then(nil, 0, ""); return }
        let n = min(256, max(1, levels.count))
        let wave = (0..<n).map { i in UInt8(max(0, min(255, (levels[safe: i * levels.count / n] ?? 0) * 255))) }
        then(file, seconds, Data(wave).base64EncodedString())
    }
}
