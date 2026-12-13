import CoreAudio
import Foundation
import os

/// No audio hardware or permission prompts. The fake only blocks on the setup queue.
private final class FakeInput: MusicInput, Sendable {
    enum Behavior { case success, holdPrepare, holdStart, failPrepare, failStart }
    struct Trace {
        var events: [String] = []
        var levels: MusicLevels?
        var route: (@MainActor @Sendable () -> Void)?
    }
    let behavior: Behavior
    let gate = DispatchSemaphore(value: 0)
    private let log = OSAllocatedUnfairLock(initialState: Trace())
    var trace: Trace { log.withLock { $0 } }
    init(_ behavior: Behavior = .success) { self.behavior = behavior }

    func prepare(_ levels: MusicLevels, routeChanged: @escaping @MainActor @Sendable () -> Void) -> String? {
        log.withLock {
            $0.events.append("prepare")
            $0.levels = levels
            $0.route = routeChanged
        }
        if behavior == .holdPrepare { precondition(gate.wait(timeout: .now() + 4) == .success) }
        return behavior == .failPrepare ? "prepare failed" : nil
    }

    func start() -> String? {
        log.withLock { $0.events.append("start") }
        if behavior == .holdStart { precondition(gate.wait(timeout: .now() + 4) == .success) }
        return behavior == .failStart ? "start failed" : nil
    }

    func stop() { log.withLock { $0.events.append("stop") } }
}

private func format(planar: Bool = false) -> AudioStreamBasicDescription {
    let bytes: UInt32 = planar ? 4 : 8
    return AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | (planar ? kAudioFormatFlagIsNonInterleaved : 0),
        mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes,
        mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
}

private func feed(_ levels: MusicLevels, _ hz: Double, phase: Float = 1, planar: Bool = false,
                  volume: Float = 0.5) {
    precondition(levels.configure(format(planar: planar)))
    var left: [Float] = []
    var right: [Float] = []
    for frame in 0..<48_000 {
        let value = volume * Float(sin(2 * .pi * Double(frame) * hz / 48_000))
        left.append(value)
        if planar { right.append(value * phase) } else { left.append(value * phase) }
    }
    let list = AudioBufferList.allocate(maximumBuffers: planar ? 2 : 1)
    defer { free(list.unsafeMutablePointer) }
    left.withUnsafeMutableBytes { l in
        right.withUnsafeMutableBytes { r in
            list[0] = AudioBuffer(mNumberChannels: planar ? 1 : 2, mDataByteSize: UInt32(l.count), mData: l.baseAddress)
            if planar {
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(r.count), mData: r.baseAddress)
            }
            levels.collect(UnsafePointer(list.unsafeMutablePointer))
        }
    }
}

@main
private struct MusicTests {
    @MainActor static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        fatalError("Timed out waiting for fake input")
    }

    static func stereo() {
        let levels = MusicLevels()
        feed(levels, 55)
        let inPhase = levels.takePeak()
        precondition(inPhase > 0.32 && inPhase < 0.34)
        precondition(levels.takePeak() == 0)
        for planar in [false, true] {
            feed(levels, 55, phase: -1, planar: planar)
            precondition(abs(levels.takePeak() - inPhase) < 0.0001)
            feed(levels, 150, planar: planar)
            precondition(abs(levels.takePeak() - 0.25) < 0.001)
        }
        var invalid = format()
        invalid.mFormatFlags = kAudioFormatFlagIsSignedInteger
        precondition(!levels.configure(invalid))
        invalid = format()
        invalid.mSampleRate = .nan
        precondition(!levels.configure(invalid))
        var bad: [Float] = [.nan, 1, 1, 1]
        bad.withUnsafeMutableBytes { samples in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: 16, mData: samples.baseAddress))
            levels.collect(&list)
            list.mBuffers.mDataByteSize = 15
            levels.collect(&list)
            list.mBuffers.mData = nil
            levels.collect(&list)
            precondition(levels.takePeak() == 0)
            levels.cancel()
            precondition(!levels.configure(format()))
        }
    }

    @MainActor static func cancellation(_ behavior: FakeInput.Behavior) async {
        let input = FakeInput(behavior)
        let music = MusicTap { input }
        music.startAsync { _ in fatalError("Canceled completion escaped") }
        let pending = behavior == .holdStart ? ["prepare", "start"] : ["prepare"]
        await waitUntil { input.trace.events == pending }
        let levels = input.trace.levels!
        feed(levels, 55)
        music.stopAsync()
        music.stopAsync()
        precondition(levels.cancelled && levels.takePeak() == 0 && music.level() == 0)
        input.gate.signal()
        await waitUntil { input.trace.events == pending + ["stop"] }
        input.trace.route?()
        precondition(input.trace.events == pending + ["stop"])
    }

    @MainActor static func failure(_ behavior: FakeInput.Behavior) async {
        let input = FakeInput(behavior)
        let music = MusicTap { input }
        var error: String?
        music.startAsync { error = $0 }
        await waitUntil { error != nil }
        precondition(error == (behavior == .failStart ? "start failed" : "prepare failed"))
        precondition(input.trace.events == (behavior == .failStart
            ? ["prepare", "start", "stop"] : ["prepare", "stop"]))
        precondition(input.trace.levels!.cancelled && music.level() == 0)
    }

    @MainActor static func routeChange() async {
        let first = FakeInput(), second = FakeInput()
        let inputs = OSAllocatedUnfairLock(initialState: [first, second])
        let music = MusicTap { inputs.withLock { $0.removeFirst() } }
        var completed = 0
        music.startAsync { error in
            precondition(error == nil)
            completed += 1
        }
        await waitUntil { completed == 1 }
        feed(first.trace.levels!, 55)
        precondition(music.level() == 1)
        first.trace.route?()
        precondition(first.trace.levels!.cancelled && music.level() == 0)
        await waitUntil { completed == 2 }
        precondition(first.trace.events == ["prepare", "start", "stop"])
        first.trace.route?() // old listener must not restart the new route
        feed(second.trace.levels!, 55, volume: 0.04)
        precondition(music.level() == 1)
        music.stopAsync()
        await waitUntil { second.trace.events == ["prepare", "start", "stop"] }
        precondition(music.level() == 0)
    }

    @MainActor static func rapidReplacement() async {
        let blocked = FakeInput(.holdPrepare), latest = FakeInput()
        let inputs = OSAllocatedUnfairLock(initialState: [blocked, latest])
        var music: MusicTap? = MusicTap { inputs.withLock { $0.removeFirst() } }
        music?.startAsync { _ in fatalError("Replaced start completed") }
        await waitUntil { blocked.trace.events == ["prepare"] }
        for _ in 0..<10 {
            music?.startAsync { _ in fatalError("Stale request completed") }
        }
        var ready = false
        music?.startAsync { ready = $0 == nil }
        blocked.gate.signal()
        await waitUntil { ready }
        precondition(blocked.trace.events == ["prepare", "stop"])
        precondition(latest.trace.events == ["prepare", "start"])
        music = nil
        await waitUntil { latest.trace.events == ["prepare", "start", "stop"] }
        precondition(latest.trace.levels!.cancelled)
    }

    @MainActor static func main() async {
        stereo()
        await cancellation(.holdPrepare)
        await cancellation(.holdStart)
        await failure(.failPrepare)
        await failure(.failStart)
        await routeChange()
        await rapidReplacement()
        print("Music tests passed: stereo, malformed inputs, cancellation, cleanup, rapid changes, route change and gain reset.")
    }
}
