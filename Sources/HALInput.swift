import AudioToolbox
import CoreAudio
import Foundation

/// Input-only AUHAL. The owner selects a device already running at 48 kHz.
/// This class never sets a device property, sample rate or hardware buffer size.
/// Only start() starts capture. stop() keeps the recorded samples until the
/// next take(), discard(), start() or invalidate(). The input callback is entirely in HALCore.c.
final class HALInput: @unchecked Sendable {
    private struct Failure: LocalizedError {
        let operation: String
        let status: OSStatus
        var errorDescription: String? { "AUHAL \(operation) (OSStatus \(status))" }
    }

    private static let rate = 48_000
    private static let capacity = UInt32(rate * 600)
    // Only serializes calls from the owner. The audio thread never takes this lock.
    private let control = NSLock()
    private var unit: AudioUnit?
    private var core: OpaquePointer?
    // Keep the published lifecycle flag independent of the potentially slow hardware calls.
    private let state = NSLock()
    private var running = false
    private var meteredCount = 0
    private var meter: Float = 0
    private var initialized = false
    private var stopFailed = false

    var isRunning: Bool {
        state.lock()
        defer { state.unlock() }
        return running
    }

    private func publishRunning(_ value: Bool) {
        state.lock()
        running = value
        state.unlock()
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw Failure(operation: operation, status: status) }
    }

    init(device: AudioDeviceID) throws {
        guard device != kAudioObjectUnknown else {
            throw Failure(operation: "unknown device", status: kAudio_ParamError)
        }
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw Failure(operation: "component not found", status: kAudioUnitErr_InvalidProperty)
        }
        var instance: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &instance), "create")
        guard let instance else {
            throw Failure(operation: "create", status: kAudioUnitErr_Uninitialized)
        }
        unit = instance
        do {
            try configure(instance, device: device)
        } catch {
            invalidate()
            throw error
        }
    }

    private func configure(_ instance: AudioUnit, device: AudioDeviceID) throws {
        func set<T>(_ key: AudioUnitPropertyID, _ scope: AudioUnitScope,
                    _ bus: AudioUnitElement, _ value: T, _ label: String) throws {
            let status = withUnsafeBytes(of: value) { bytes in
                AudioUnitSetProperty(instance, key, scope, bus, bytes.baseAddress, UInt32(bytes.count))
            }
            try Self.check(status, label)
        }
        // TN2091. Bus 1 captures, bus 0 plays. Enable input before choosing the device.
        try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1), "enable input")
        try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0), "disable output")
        try set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device, "select input")

        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: hardware))
        try Self.check(AudioUnitGetProperty(instance, kAudioUnitProperty_StreamFormat,
                                           kAudioUnitScope_Input, 1, &hardware, &size), "device format")
        guard hardware.mSampleRate == Double(Self.rate), hardware.mChannelsPerFrame > 0 else {
            throw Failure(operation: "requires a 48 kHz input, received \(hardware.mSampleRate) Hz, \(hardware.mChannelsPerFrame) channels",
                          status: kAudioUnitErr_FormatNotSupported)
        }

        // Configure the *client* side only. A single mono buffer receives channel 0.
        let mono = AudioStreamBasicDescription(
            mSampleRate: hardware.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, mono, "client format")
        if hardware.mChannelsPerFrame > 1 {
            try set(kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, Int32(0), "channel map")
        }

        var maxFrames: UInt32 = 0
        size = UInt32(MemoryLayout.size(ofValue: maxFrames))
        try Self.check(AudioUnitGetProperty(instance, kAudioUnitProperty_MaximumFramesPerSlice,
                                           kAudioUnitScope_Global, 0, &maxFrames, &size), "maximum slice size")
        // A scratch buffer is local storage, not a request for a larger I/O quantum.
        guard let storage = MimoHALCreate(instance, Self.capacity, max(maxFrames, 4096)) else {
            throw Failure(operation: "allocate buffers", status: kAudio_MemFullError)
        }
        core = storage
        try Self.check(MimoHALInstall(storage), "install callback")
        try Self.check(AudioUnitInitialize(instance), "initialize")
        initialized = true
    }

    func start() throws {
        control.lock()
        defer { control.unlock() }
        guard let unit, let core, initialized else {
            throw Failure(operation: "start after invalidation", status: kAudioUnitErr_Uninitialized)
        }
        guard !running else {
            throw Failure(operation: "already running", status: kAudioUnitErr_CannotDoInCurrentContext)
        }
        stopFailed = false
        meteredCount = 0
        meter = 0
        MimoHALArm(core)
        let status = AudioOutputUnitStart(unit)
        if status != noErr {
            MimoHALDisarm(core)
            _ = AudioOutputUnitStop(unit)
            MimoHALDrain(core)
            MimoHALClear(core)
            throw Failure(operation: "start", status: status)
        }
        publishRunning(true)
    }

    private func stopLocked() {
        guard running, let unit, let core else { return }
        MimoHALDisarm(core)
        let status = AudioOutputUnitStop(unit)
        publishRunning(false)
        if status != noErr {
            // Do not retain a running I/O unit if a hot unplug broke stop().
            stopFailed = true
            disposeLocked()
        }
        MimoHALDrain(core)
    }

    private func disposeLocked() {
        guard let unit else { return }
        if initialized { AudioUnitUninitialize(unit) }
        initialized = false
        AudioComponentInstanceDispose(unit)
        self.unit = nil
    }

    func stop() {
        control.lock()
        defer { control.unlock() }
        stopLocked()
    }

    /// Do not wait for AudioOutputUnitStart, stop or teardown on the UI thread.
    /// The callback only appends beyond the prefix published by MimoHALRead.
    func snapshot() -> (count: Int, level: Float, error: Bool) {
        guard control.try() else { return (0, 0, false) }
        defer { control.unlock() }
        guard let core else { return (0, 0, false) }
        let r = MimoHALRead(core)
        let count = Int(r.count)
        if count > meteredCount, let data = r.samples {
            let length = min(count, Self.rate / 50)
            let window = UnsafeBufferPointer(start: data.advanced(by: count - length), count: length)
            let rms = sqrt(window.reduce(Float(0)) { $0 + $1 * $1 } / Float(length))
            meter = max(meter * 0.78, min(1, rms * 14))
            meteredCount = count
        }
        // A single missed callback should not discard a valid long recording.
        // The owner also watches count for a stalled device.
        return (count, meter, stopFailed || (count == 0 && r.drops > 0))
    }

    private func clearLocked(_ storage: OpaquePointer) {
        MimoHALClear(storage)
        meteredCount = 0
        meter = 0
        stopFailed = false
    }

    /// Cancel a stopped take without copying it out of the C storage.
    func discard() {
        control.lock()
        defer { control.unlock() }
        guard !running, let core else { return }
        clearLocked(core)
    }

    private static func retainedFrames(_ count: Int, start: Double?, until: Double?) -> Int {
        guard let until else { return count }
        guard let start, start.isFinite, until.isFinite, until > start else { return 0 }
        let frames = (until - start) * Double(rate)
        guard frames < Double(count) else { return count }
        // Suppress sub-nanosecond cancellation around an exact frame boundary.
        return min(count, Int(frames + 0.0001))
    }

    /// Times are host-clock seconds. frames is the first block's length, not
    /// the device's configured quantum. samples.count is the whole recording.
    /// drops counts render/storage failures, not unobservable driver losses.
    func read() -> (samples: [Float], firstCallback: Double?, firstSample: Double?, frames: Int, drops: Int) {
        control.lock()
        defer { control.unlock() }
        guard let core else { return ([], nil, nil, 0, 0) }
        return copyLocked(core, until: nil)
    }

    /// Call after stop(), on the owner's serial queue. A deadline must be seconds
    /// in the AudioGetCurrentHostTime clock domain. Erase even the clipped tail.
    func take(until hostTime: Double? = nil) -> (samples: [Float], firstCallback: Double?, firstSample: Double?, frames: Int, drops: Int) {
        control.lock()
        defer { control.unlock() }
        guard !running, let core else { return ([], nil, nil, 0, 0) }
        defer { clearLocked(core) }
        return copyLocked(core, until: hostTime)
    }

    private func copyLocked(_ core: OpaquePointer, until: Double?) -> (samples: [Float], firstCallback: Double?, firstSample: Double?, frames: Int, drops: Int) {
        let r = MimoHALRead(core)
        func seconds(_ time: UInt64) -> Double? {
            time == 0 ? nil : Double(AudioConvertHostTimeToNanos(time)) / 1_000_000_000
        }
        let first = seconds(r.sampleHostTime)
        let callback = seconds(r.callbackHostTime)
        // If the driver omitted host time, the callback is a conservative later bound.
        let count = Self.retainedFrames(Int(r.count), start: first ?? callback, until: until)
        let samples = Array(UnsafeBufferPointer(start: r.samples, count: count))
        return (samples, callback, first,
                Int(r.firstFrames), Int(r.drops) + (stopFailed ? 1 : 0))
    }

    func invalidate() {
        control.lock()
        defer { control.unlock() }
        stopLocked()
        disposeLocked()
        if let core {
            MimoHALDestroy(core)
            self.core = nil
        }
    }

    deinit { invalidate() }
}
