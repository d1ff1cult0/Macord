import AVFoundation

enum Speech {
    private static var voice: AVSpeechSynthesizer?
    static func say(_ s: String) { if voice == nil { voice = AVSpeechSynthesizer() }; voice!.stopSpeaking(at: .immediate); voice!.speak(AVSpeechUtterance(string: s)) }
}
