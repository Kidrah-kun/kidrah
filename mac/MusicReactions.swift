import AVFoundation
import AppKit
import CoreAudio
import SoundAnalysis
import os

struct MusicPulse {
    private(set) var level = 0.0
    private(set) var lastAudible = -Double.infinity
    private(set) var lastBeat = -Double.infinity
    private var lastMusic = -Double.infinity
    private var envelope = 0.0
    private var baseline = 0.0

    mutating func ingest(rms: Double, at time: Double) {
        if rms >= 0.004 { lastAudible = time }
        envelope = 0.45 * rms + 0.55 * envelope
        baseline = 0.025 * rms + 0.975 * baseline
        level = min(1, envelope * 7.5)
        if envelope > max(0.013, baseline * 1.42), time - lastBeat >= 0.23 {
            lastBeat = time
        }
    }

    mutating func classify(confidence: Double, at time: Double) {
        if confidence >= 0.48 { lastMusic = time }
    }

    func isPlaying(at time: Double) -> Bool {
        time - lastMusic < 3.0 && time - lastAudible < 1.25
    }

    func bounce(at time: Double) -> Double {
        guard isPlaying(at: time) else { return 0 }
        return exp(-max(0, time - lastBeat) * 11) * min(1, 0.45 + level)
    }
}

@MainActor
final class MusicReactions: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var starting = false
    @Published private(set) var problem: String?
    @Published private(set) var playing = false
    @Published private(set) var bounce = 0.0
    private var monitor: MusicAudioMonitor?

    func toggle() {
        guard !starting else { return }
        if let monitor {
            monitor.stop()
            self.monitor = nil
            UserDefaults.standard.set(false, forKey: "kidrahRestoreMusicDetection")
            enabled = false
            playing = false
            bounce = 0
            problem = nil
        } else {
            beginMonitoring()
        }
    }

    func restore() {
        guard UserDefaults.standard.bool(forKey: "kidrahRestoreMusicDetection") else { return }
        beginMonitoring()
    }

    private func beginMonitoring() {
        guard !enabled, !starting else { return }
        starting = true
        problem = nil
        Task { await start() }
    }

    func refresh() {
        let sample = monitor?.snapshot
        let now = ProcessInfo.processInfo.systemUptime
        let next = sample?.isPlaying(at: now) ?? false
        if next != playing { playing = next }
        let impulse = sample?.bounce(at: now) ?? 0
        if abs(impulse - bounce) > 0.025 || (impulse == 0 && bounce != 0) { bounce = impulse }
    }

    private func start() async {
        defer { starting = false }
        guard Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") is String else {
            problem = "Launch the bundled Kidrah app with npm start to enable music detection."
            return
        }
        do {
            let monitor = try await Task.detached(priority: .userInitiated) {
                let audio = MusicAudioMonitor()
                try audio.start()
                return audio
            }.value
            self.monitor = monitor
            enabled = true
            UserDefaults.standard.set(true, forKey: "kidrahRestoreMusicDetection")
        } catch {
            problem = "Kidrah couldn’t access system audio. Check System Audio Recording permission and retry. (\(error.localizedDescription))"
        }
    }
}

// The Core Audio callback runs on the private queue and owns the analyzer's frame cursor.
// Model callbacks and the UI only access the locked summary.
private final class MusicAudioMonitor: NSObject, SNResultsObserving, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.kidrah.music")
    private let state = OSAllocatedUnfairLock(initialState: MusicPulse())
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var analyzer: SNAudioStreamAnalyzer?
    private var frame: AVAudioFramePosition = 0

    var snapshot: MusicPulse { state.withLock { $0 } }

    func start() throws {
        do {
            let tapDescription = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownAudioProcess())
            tapDescription.name = "Kidrah music detection"
            tapDescription.isPrivate = true
            tapDescription.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(tapDescription, &tap))

            var asbd = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var address = Self.property(kAudioTapPropertyFormat)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd))
            guard let format = AVAudioFormat(streamDescription: &asbd), format.commonFormat == .pcmFormatFloat32 else {
                throw CocoaError(.featureUnsupported)
            }
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.overlapFactor = 0.5
            let analyzer = SNAudioStreamAnalyzer(format: format)
            try analyzer.add(request, withObserver: self)
            self.analyzer = analyzer

            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Kidrah private audio input",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: tapDescription.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
                ],
            ]
            try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &device))
            try check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, queue) { [weak self] _, input, _, _, _ in
                self?.receive(input, format: format)
            })
            try check(AudioDeviceStart(device, callback))
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
            self.callback = nil
        }
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
    }

    private func receive(_ input: UnsafePointer<AudioBufferList>, format: AVAudioFormat) {
        let incoming = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let bytes = incoming.first?.mDataByteSize, bytes > 0 else { return }
        let width = format.streamDescription.pointee.mBytesPerFrame
        guard width > 0, let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: bytes / width) else { return }
        audio.frameLength = bytes / width
        let destinations = UnsafeMutableAudioBufferListPointer(audio.mutableAudioBufferList)
        guard destinations.count == incoming.count else { return }
        for (source, destination) in zip(incoming, destinations) {
            guard let from = source.mData, let to = destination.mData else { return }
            memcpy(to, from, Int(min(source.mDataByteSize, destination.mDataByteSize)))
        }
        if let samples = audio.floatChannelData?[0] {
            let count = Int(audio.frameLength)
            let stride = audio.stride
            let squares = (0..<count).reduce(0.0) { sum, index in
                let value = Double(samples[index * stride])
                return sum + value * value
            }
            state.withLock { $0.ingest(rms: sqrt(squares / Double(count)), at: ProcessInfo.processInfo.systemUptime) }
        }
        analyzer?.analyze(audio, atAudioFramePosition: frame)
        frame += AVAudioFramePosition(audio.frameLength)
    }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let confidence = result.classifications.first(where: { $0.identifier == "music" })?.confidence ?? 0
        state.withLock { $0.classify(confidence: confidence, at: ProcessInfo.processInfo.systemUptime) }
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    private static func ownAudioProcess() -> [AudioObjectID] {
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process)
        return status == noErr && process != kAudioObjectUnknown ? [process] : []
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
