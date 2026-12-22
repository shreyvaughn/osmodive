import CoreAudio
import Foundation

/// Finds another app that is recording, such as a dictation app or a call, so Dive can leave the microphone to it.
enum OtherMic {
    /// Apple's own background listeners are always on. Only these are the owner talking to something else.
    private static let apple: Set<String> = ["com.apple.FaceTime", "com.apple.avconferenced", "com.apple.VoiceMemos", "com.apple.QuickTimePlayerX", "com.apple.PhotoBooth", "com.apple.WebKit.GPU"]

    /// The bundle name of the app, or nil. Reads no sound.
    nonisolated static func recording() async -> String? {
        var list = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return nil }
        for id in ids {
            var key = address(kAudioProcessPropertyIsRunningInput), on: UInt32 = 0, length = UInt32(4)
            guard AudioObjectGetPropertyData(id, &key, 0, nil, &length, &on) == noErr, on != 0 else { continue }
            var name = address(kAudioProcessPropertyBundleID), text: Unmanaged<CFString>?
            length = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &name, 0, nil, &length, &text) == noErr, let bundle = text?.takeRetainedValue() as String?, !bundle.isEmpty,
                  bundle != Bundle.main.bundleIdentifier, !bundle.hasPrefix("com.apple.") || apple.contains(bundle) else { continue }
            return bundle
        }
        return nil
    }

    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
