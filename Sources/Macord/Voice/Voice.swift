import AppKit

/// The voice channel or call you're in.
final class Voice {
    static let shared = Voice()
    private(set) var channel: Channel?
    private(set) var muted = UserDefaults.standard.bool(forKey: "muted")
    private(set) var deafened = UserDefaults.standard.bool(forKey: "deafened")
    private(set) var isConnected = false
    private(set) var isPrivate = false
    private(set) var stateText = ""
    var inputDevice: String? { get { UserDefaults.standard.string(forKey: "inputDevice") } set { UserDefaults.standard.set(newValue, forKey: "inputDevice") } }
    var outputDevice: String? { get { UserDefaults.standard.string(forKey: "outputDevice") } set { UserDefaults.standard.set(newValue, forKey: "outputDevice") } }
    var sensitivity: Float { get { UserDefaults.standard.object(forKey: "sensitivity") as? Float ?? -50 } set { UserDefaults.standard.set(newValue, forKey: "sensitivity") } }
    var processing: Bool { get { UserDefaults.standard.object(forKey: "processing") as? Bool ?? true } set { UserDefaults.standard.set(newValue, forKey: "processing") } }
    private struct Observer { weak var owner: AnyObject?; let handler: () -> Void }
    private var observers: [Observer] = []
    func observe(_ o: AnyObject, _ f: @escaping () -> Void) { observers.append(.init(owner: o, handler: f)) }
    private func emit() { observers.removeAll { $0.owner == nil }; observers.forEach { $0.handler() } }
    func isSpeaking(_ id: Snowflake) -> Bool { false }
    func volume(of id: Snowflake) -> Float { 1 }
    func setVolume(_ v: Float, for id: Snowflake) {}
    func toggleMute() { muted.toggle(); emit() }
    func toggleDeafen() { deafened.toggle(); emit() }
    func join(_ c: Channel, ring: Bool = false) {}
    func leave() {}
}
