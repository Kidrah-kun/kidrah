import AVFoundation
import AudioToolbox
import CoreAudio

enum VoiceInput {
    struct Device: Identifiable {
        let id: String
        let name: String
        let object: AudioObjectID
    }

    static func devices() -> [Device] {
        objects(kAudioHardwarePropertyDevices).compactMap { object in
            var input = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                   mScope: kAudioDevicePropertyScopeInput,
                                                   mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(object, &input, 0, nil, &size) == noErr, size > 0,
                  let name = string(kAudioObjectPropertyName, object),
                  let id = string(kAudioDevicePropertyDeviceUID, object) else { return nil }
            return Device(id: id, name: name, object: object)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func select(_ id: String, on node: AVAudioInputNode) -> Bool {
        guard let unit = node.audioUnit else { return false }
        var device: AudioDeviceID = kAudioObjectUnknown
        if id.isEmpty {
            var address = property(kAudioHardwarePropertyDefaultInputDevice)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
                return false
            }
        } else {
            guard let object = devices().first(where: { $0.id == id })?.object else { return false }
            device = object
        }
        guard device != kAudioObjectUnknown else { return false }
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                                    UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = property(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioObjectID>.size else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let status = objects.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride)) : []
    }

    private static func string(_ selector: AudioObjectPropertySelector, _ object: AudioObjectID) -> String? {
        var address = property(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
