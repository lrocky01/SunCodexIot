import Foundation
import CoreAudio

struct AudioRoute {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func word(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size), a = address(selector)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
    }
    static func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        let value = UnsafeMutablePointer<CFString?>.allocate(capacity: 1)
        value.initialize(to: nil)
        defer { value.deinitialize(count: 1); value.deallocate() }
        var size = UInt32(MemoryLayout<CFString?>.size), a = address(selector)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee as String?
    }

    static func list(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(selector), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: Int(size)/MemoryLayout<AudioObjectID>.size)
        let status = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(system, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? values : []
    }
    static var defaultInput: AudioObjectID? { word(system, kAudioHardwarePropertyDefaultInputDevice) }
    static func setInput(_ device: AudioObjectID) -> Bool {
        var a = address(kAudioHardwarePropertyDefaultInputDevice), value = device
        return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr && defaultInput == device
    }
    static func stickCInput() -> AudioObjectID? {
        list(kAudioHardwarePropertyDevices).first { id in
            guard text(id, kAudioObjectPropertyName) == "StickC-Codex-Probe" else { return false }
            var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), bytes: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &bytes) == noErr && bytes > 0
        }
    }
    @available(macOS 14.2, *)
    static func codexIsCapturing() -> Bool {
        list(kAudioHardwarePropertyProcessObjectList).contains { object in
            guard word(object, kAudioProcessPropertyIsRunningInput) == 1,
                  let bundle = text(object, kAudioProcessPropertyBundleID) else { return false }
            return bundle == "com.openai.codex" || bundle.hasPrefix("com.openai.codex.")
        }
    }
}
