import CoreAudio
import Foundation
import os

/// A request owns its own audio measurements. Stopping invalidates it immediately,
/// even when macOS is holding a Core Audio call open for a permission prompt.
@MainActor
final class MusicTap {
    private let worker = AudioWorker()
    private let makeInput: @Sendable () -> any MusicInput
    private var current: MusicLevels?
    private var envelope = 0.0
    private var peak = 0.02

    init(makeInput: @escaping @Sendable () -> any MusicInput = { SystemAudioInput() }) {
        self.makeInput = makeInput
    }

    deinit {
        current?.cancel()
        worker.stop()
    }

    func startAsync(done: @escaping @MainActor @Sendable (String?) -> Void) {
        stopAsync()
        let levels = MusicLevels()
        current = levels
        worker.start(makeInput, levels: levels, routeChanged: { [weak self] in
            guard let self, self.current === levels else { return }
            self.startAsync(done: done)
        }, completion: { [weak self] error in
            guard let self, self.current === levels else { return }
            if error != nil { self.stopAsync() }
            done(error)
        })
    }

    func stopAsync() {
        guard let current else { return }
        current.cancel()
        self.current = nil
        envelope = 0
        peak = 0.02
        worker.stop()
    }

    /// Fast attack, slower release. Track the recent peak for auto-gain.
    func level() -> Double {
        guard let current else { return 0 }
        let raw = Double(current.takePeak())
        envelope = raw > envelope ? raw : envelope * 0.82 + raw * 0.18
        peak = max(raw, peak * 0.995, 0.004)
        return min(1, max(0, (envelope / peak - 0.25) / 0.75))
    }
}

/// Only the setup queue calls these methods, including for failed or canceled starts.
protocol MusicInput: AnyObject {
    func prepare(_ levels: MusicLevels, routeChanged: @escaping @MainActor @Sendable () -> Void) -> String?
    func start() -> String?
    func stop()
}

/// All device handles and the active input stay on one FIFO queue. Never wait for
/// the queue on the main thread, including during termination.
private final class AudioWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lidlight.musictap.setup")
    private var active: (any MusicInput)?

    func start(_ makeInput: @escaping @Sendable () -> any MusicInput, levels: MusicLevels,
               routeChanged: @escaping @MainActor @Sendable () -> Void,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        queue.async {
            guard !levels.cancelled else { return }
            let input = makeInput()
            var error = input.prepare(levels, routeChanged: routeChanged)
            if error == nil && !levels.cancelled { error = input.start() }
            if error != nil || levels.cancelled {
                input.stop()
            } else {
                self.active = input
            }
            if !levels.cancelled {
                let result = error
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    func stop() {
        queue.async {
            self.active?.stop()
            self.active = nil
        }
    }
}

/// The callback never waits for a contended lock. Only filter history and a
/// scalar peak survive a buffer. Each channel advances once per sample frame.
final class MusicLevels: Sendable {
    private struct State {
        var cancelled = false
        var alpha: Float = 0
        var left: Float = 0
        var right: Float = 0
        var peak: Float = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    var cancelled: Bool { state.withLock { $0.cancelled } }
    func cancel() { state.withLock { $0 = State(cancelled: true) } }

    func configure(_ format: AudioStreamBasicDescription) -> Bool {
        let flags = format.mFormatFlags
        let planar = flags & kAudioFormatFlagIsNonInterleaved != 0
        guard format.mFormatID == kAudioFormatLinearPCM,
              flags & kAudioFormatFlagIsFloat != 0, flags & kAudioFormatFlagIsBigEndian == 0,
              format.mBitsPerChannel == 32, format.mChannelsPerFrame == 2,
              format.mBytesPerFrame == (planar ? 4 : 8),
              format.mSampleRate.isFinite, format.mSampleRate > 300 else { return false }
        let alpha = Float(1 - exp(-2 * Double.pi * 150 / format.mSampleRate))
        return state.withLock {
            guard !$0.cancelled else { return false }
            $0 = State(alpha: alpha)
            return true
        }
    }

    func collect(_ input: UnsafePointer<AudioBufferList>) {
        // Core Audio owns this pointer. The synchronous closure must never
        // retain or send it outside this callback.
        _ = state.withLockIfAvailableUnchecked { s in
            guard !s.cancelled, s.alpha > 0 else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard buffers.count == 1 || buffers.count == 2 else { return }
            let stride = buffers.count == 1 ? 2 : 1
            let first = buffers[0], last = buffers[buffers.count - 1]
            let bytes = Int(first.mDataByteSize)
            guard first.mNumberChannels == stride, last.mNumberChannels == stride,
                  bytes > 0, bytes == last.mDataByteSize, bytes % (4 * stride) == 0,
                  let l = first.mData, let r = last.mData,
                  Int(bitPattern: l) % 4 == 0, Int(bitPattern: r) % 4 == 0 else { return }
            let left = l.assumingMemoryBound(to: Float.self)
            let right = r.assumingMemoryBound(to: Float.self).advanced(by: stride - 1)
            let frames = bytes / (4 * stride)
            var lpL = s.left, lpR = s.right
            var sum: Float = 0
            for frame in 0..<frames {
                let i = frame * stride
                lpL += s.alpha * (left[i] - lpL)
                lpR += s.alpha * (right[i] - lpR)
                sum += lpL * lpL + lpR * lpR
            }
            guard sum.isFinite else { return }
            s.left = lpL
            s.right = lpR
            s.peak = max(s.peak, (sum / Float(frames * 2)).squareRoot())
        }
    }

    func takePeak() -> Float {
        state.withLock {
            defer { $0.peak = 0 }
            return $0.peak
        }
    }
}

private final class SystemAudioInput: MusicInput {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var started = false
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var outputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private let audioQueue = DispatchQueue(label: "lidlight.musictap.audio")

    func prepare(_ levels: MusicLevels, routeChanged: @escaping @MainActor @Sendable () -> Void) -> String? {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "Lidlight Music"

        var err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr else {
            return "Couldn't listen to system audio (error \(err)). Allow Lidlight under System Settings > Privacy & Security > Screen & System Audio Recording."
        }
        guard !levels.cancelled else { return nil }

        // A physical output device may also expose a microphone. Include only
        // the global playback tap in this private aggregate.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lidlight Music Tap",
            kAudioAggregateDeviceUIDKey: "lidlight.tap." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard err == noErr else { return "Couldn't set up the audio tap (error \(err))." }
        guard !levels.cancelled else { return nil }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        err = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &format)
        guard err == noErr, size == MemoryLayout<AudioStreamBasicDescription>.size,
              levels.configure(format) else { return "Music needs a stereo Float32 audio stream. Try another output." }

        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            DispatchQueue.main.async { routeChanged() }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outputAddress,
                                                 .main, listener) == noErr {
            outputListener = listener
        }
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, audioQueue) { _, input, _, _, _ in
            levels.collect(input)
        }
        guard err == noErr, procID != nil else { return "Couldn't read the audio tap (error \(err))." }
        return nil
    }

    func start() -> String? {
        guard let procID else { return "Couldn't read the audio tap." }
        let err = AudioDeviceStart(aggregateID, procID)
        guard err == noErr else { return "Couldn't start system audio (error \(err)). Check System Audio Recording permission." }
        started = true
        return nil
    }

    func stop() {
        if let outputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outputAddress,
                                                   .main, outputListener)
            self.outputListener = nil
        }
        if let procID, aggregateID != kAudioObjectUnknown {
            if started { AudioDeviceStop(aggregateID, procID) }
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        started = false
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}
