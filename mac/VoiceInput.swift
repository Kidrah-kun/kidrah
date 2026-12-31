import AVFoundation
import AudioToolbox
import CoreAudio

enum VoiceInput {
    struct Device: Identifiable {
        let id: String
        let name: String
        let object: AudioObjectID
        let transport: UInt32

        var bluetooth: Bool {
            transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        }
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
            var address = property(kAudioDevicePropertyTransportType)
            var transport: UInt32 = 0
            size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &transport) == noErr else { return nil }
            return Device(id: id, name: name, object: object, transport: transport)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // Opening a Bluetooth headset microphone can switch playback to call quality.
    static func preferred(_ id: String, devices: [Device], defaultID: AudioDeviceID) -> Device? {
        if !id.isEmpty, let selected = devices.first(where: { $0.id == id }) { return selected }
        return devices.first { $0.object == defaultID && !$0.bluetooth }
            ?? devices.first { $0.transport == kAudioDeviceTransportTypeBuiltIn }
            ?? devices.first { $0.transport == kAudioDeviceTransportTypeUSB }
    }

    static func select(_ id: String, on node: AVAudioInputNode) throws -> Device {
        if node.isVoiceProcessingEnabled { try node.setVoiceProcessingEnabled(false) }
        var address = property(kAudioHardwarePropertyDefaultInputDevice)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultID = AudioDeviceID(kAudioObjectUnknown)
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &defaultID) != noErr {
            defaultID = AudioDeviceID(kAudioObjectUnknown)
        }
        guard let selected = preferred(id, devices: devices(), defaultID: defaultID),
              let unit = node.audioUnit else { throw CocoaError(.featureUnsupported) }
        var device = AudioDeviceID(kAudioObjectUnknown)
        size = UInt32(MemoryLayout<AudioDeviceID>.size)
        if AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                &device, &size) == noErr, device == selected.object { return selected }
        device = selected.object
        size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &device, size) == noErr else { throw CocoaError(.featureUnsupported) }
        return selected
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
