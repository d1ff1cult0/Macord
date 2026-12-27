import CoreAudio
import Foundation

enum AudioDevices {
    struct Device { var id: AudioDeviceID; var uid: String; var name: String }

    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }

    private static func string(_ id: AudioDeviceID, _ s: AudioObjectPropertySelector) -> String {
        var a = address(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v?.takeRetainedValue() as String? ?? "" : ""
    }

    static func list(input: Bool) -> [Device] {
        var a = address(kAudioHardwarePropertyDevices), n: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &n) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(n) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &n, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var s = address(kAudioDevicePropertyStreams, input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput), size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &size) == noErr, size > 0 else { return nil }
            let name = string(id, kAudioObjectPropertyName)
            return name.isEmpty || name.hasPrefix("CADefaultDeviceAggregate") ? nil : Device(id: id, uid: string(id, kAudioDevicePropertyDeviceUID), name: name)
        }
    }

    static func find(_ uid: String?, input: Bool) -> AudioDeviceID? { uid.flatMap { u in list(input: input).first { $0.uid == u }?.id } }
}
