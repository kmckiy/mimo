import AVFoundation
import AudioToolbox
import CoreAudio
import OSLog

enum MicRoute: Equatable, Sendable {
    case builtIn, system, device(String)

    var rawValue:String {
        switch self {
        case .builtIn: return "builtIn"
        case .system: return "system"
        case .device(let id): return "device:" + id
        }
    }

    init?(rawValue:String) {
        switch rawValue {
        case "builtIn": self = .builtIn
        case "system": self = .system
        default:
            guard rawValue.hasPrefix("device:"), rawValue.count > 7 else { return nil }
            self = .device(String(rawValue.dropFirst(7)))
        }
    }
    var logName:String {
        switch self {
        case .builtIn: return "builtIn"
        case .system: return "system"
        case .device: return "selected"
        }
    }

    struct Device {
        let id: AudioDeviceID
        let uid: String
        let name: String
        let builtIn: Bool
        let isDefault: Bool
        let bluetooth: Bool
        var route: MicRoute { builtIn ? .builtIn : .device(uid) }
    }

    static var systemInputID: AudioDeviceID {
        number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
    }

    static func internalUID() -> String? { inputs().first(where:{ $0.builtIn })?.uid }

    private static func string(_ id:AudioObjectID,_ prop:AudioObjectPropertySelector) -> String? {
        var key = AudioObjectPropertyAddress(mSelector:prop,mScope:kAudioObjectPropertyScopeGlobal,mElement:0)
        var object: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue:object))
        guard AudioObjectGetPropertyData(id,&key,0,nil,&size,&object) == noErr else { return nil }
        return object?.takeRetainedValue() as String?
    }
    private static func number(_ id:AudioObjectID,_ prop:AudioObjectPropertySelector) -> UInt32 {
        var key = AudioObjectPropertyAddress(mSelector:prop,mScope:kAudioObjectPropertyScopeGlobal,mElement:0)
        var result:UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id,&key,0,nil,&size,&result) == noErr ? result : 0
    }

    /// The UID stays on this Mac and is never written to diagnostic logs.
    static func inputs() -> [Device] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let defaultInput = systemInputID
        var devices = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDevices,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:0)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system,&devices,0,nil,&bytes) == noErr, bytes >= 4 else { return [] }
        var ids = [AudioObjectID](repeating:0,count:Int(bytes)/MemoryLayout<AudioObjectID>.size)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system,&devices,0,nil,&bytes,$0.baseAddress!)
        }
        guard status == noErr else { return [] }
        var items = [Device]()
        for id in ids where id != kAudioObjectUnknown {
            var key = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreams,
                                                 mScope:kAudioObjectPropertyScopeInput,mElement:0)
            var size:UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id,&key,0,nil,&size) == noErr, size > 0,
                  number(id,kAudioDevicePropertyDeviceIsAlive) != 0,
                  let uid = string(id,kAudioDevicePropertyDeviceUID), !uid.isEmpty,
                  let name = string(id,kAudioObjectPropertyName), !name.isEmpty else { continue }
            let t = number(id,kAudioDevicePropertyTransportType)
            items.append(Device(id:id,uid:uid,name:name,builtIn:t == kAudioDeviceTransportTypeBuiltIn,
                                isDefault:id == defaultInput,
                                bluetooth:t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE))
        }
        return items.sorted { a,b in
            if a.builtIn != b.builtIn { return a.builtIn }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

private let micLog = Logger(subsystem:"io.github.kmckiy.mimo",category:"Capture")
private func uptime() -> Double { ProcessInfo.processInfo.systemUptime }
private func millis(_ duration: Double) -> Int { max(0,Int((duration*1000).rounded())) }

/// The gate closes on the input event itself. Any pending device callbacks after
/// that point are ignored, even while the hardware driver is returning its buffers.
final class TakeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = [Float]()
    private var accepting = true
    private var peak: Float = 0
    private var failure = false
    private var first: Double?
    private var meter: (() -> (count:Int,level:Float,error:Bool))?
    func attachMeter(_ read:@escaping () -> (count:Int,level:Float,error:Bool)) {
        lock.lock(); defer {lock.unlock()}
        if accepting { meter = read }
    }
    let pressed: Double
    init(pressed:Double) { self.pressed = pressed; data.reserveCapacity(PCM.rate*8) }
    var isOpen:Bool { lock.lock(); defer { lock.unlock() }; return accepting }
    func fail() { lock.lock(); failure = true; lock.unlock() }
    func snapshot() -> (count:Int,level:Float,error:Bool) {
        lock.lock()
        let currentMeter = meter
        let fallback = (data.count,peak,failure)
        lock.unlock()
        if fallback.2 { return fallback }
        return currentMeter?() ?? fallback
    }
    func append(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard accepting else { return false }
        let count = min(samples.count,PCM.rate*PCM.maxSeconds-data.count)
        guard count > 0 else { return true }
        if first == nil { first = uptime() }
        let frames = samples.prefix(count)
        data.append(contentsOf:frames)
        peak = max(peak*0.78, min(1,sqrt(frames.reduce(0) { $0 + $1*$1 } / Float(count))*14))
        return true
    }
    func close() -> ([Float], Int?) {
        lock.lock(); defer { lock.unlock() }
        accepting = false; meter = nil
        let result = data
        data = []; peak = 0
        return (result,first.map { millis($0-pressed) })
    }
}

/// All hardware control is serial. On key down only AudioQueueStart remains.
/// An idle queue owns preallocated buffers, never running audio hardware.
private final class HardwareQueue {
    let route: MicRoute
    private var queue:AudioQueueRef?
    private var buffers:[AudioQueueBufferRef] = []
    private var ready = false
    private let receiveLock = NSLock()
    private var receiver:TakeBuffer?
    private var active = false
    private static let frames = 320   // 20 ms, even on a 48 kHz physical input
    private static let audioBytes = UInt32(frames*MemoryLayout<Float>.size)

    init(_ route:MicRoute) throws {
        self.route = route
        var format = AudioStreamBasicDescription(mSampleRate:Double(PCM.rate),mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagsNativeFloatPacked,mBytesPerPacket:4,mFramesPerPacket:1,
            mBytesPerFrame:4,mChannelsPerFrame:1,mBitsPerChannel:32,mReserved:0)
        var input:AudioQueueRef?
        let status = AudioQueueNewInput(&format,{ ref,queue,buffer,_,_,_ in
            guard let ref else { return }
            let owner = Unmanaged<HardwareQueue>.fromOpaque(ref).takeUnretainedValue()
            owner.receive(queue,buffer)
        },Unmanaged.passUnretained(self).toOpaque(),nil,nil,0,&input)
        guard status == noErr,let input else { throw MimoError.changedInput }
        self.queue = input
        do {
            if route != .system {
                guard let device = MicRoute.inputs().first(where: { $0.route == route }) else { throw MimoError.changedInput }
                let uid = device.uid as CFString
                let result = withExtendedLifetime(uid) {
                    var value = Unmanaged.passUnretained(uid)
                    return AudioQueueSetProperty(input,kAudioQueueProperty_CurrentDevice,&value,
                                                 UInt32(MemoryLayout<Unmanaged<CFString>>.size))
                }
                guard result == noErr else { throw MimoError.changedInput }
            }
            for _ in 0..<8 {
                var buffer: AudioQueueBufferRef?
                guard AudioQueueAllocateBuffer(input,Self.audioBytes,&buffer) == noErr,let buffer
                else { throw MimoError.changedInput }
                buffers.append(buffer)
            }
            try enqueue()
        } catch { invalidate(); throw error }
    }

    var isRunning:Bool {
        guard let queue else { return false }
        var state:UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioQueueGetProperty(queue,kAudioQueueProperty_IsRunning,&state,&size) == noErr && state != 0
    }

    private func enqueue() throws {
        guard let queue else { throw MimoError.changedInput }
        for b in buffers {
            b.pointee.mAudioDataByteSize = 0
            guard AudioQueueEnqueueBuffer(queue,b,0,nil) == noErr else { throw MimoError.changedInput }
        }
        ready = true
    }
    private func receive(_ q:AudioQueueRef,_ buf:AudioQueueBufferRef) {
        receiveLock.lock(); let target = receiver; receiveLock.unlock()
        guard let target else { return }
        let data = buf.pointee.mAudioData.assumingMemoryBound(to:Float.self)
        let count = Int(buf.pointee.mAudioDataByteSize)/MemoryLayout<Float>.size
        if target.append(UnsafeBufferPointer(start:data,count:count)),target.isOpen {
            if AudioQueueEnqueueBuffer(q,buf,0,nil) != noErr && target.isOpen { target.fail() }
        }
    }
    func begin(_ take:TakeBuffer) throws {
        guard let queue,!active else { throw MimoError.changedInput }
        if !ready { try enqueue() }
        guard take.isOpen else { return }
        receiveLock.lock(); receiver = take; receiveLock.unlock()
        ready = false
        let result = AudioQueueStart(queue,nil)
        guard result == noErr else {
            receiveLock.lock(); receiver = nil; receiveLock.unlock()
            micLog.error("queue start failed status=\(result,privacy:.public)")
            throw MimoError.changedInput
        }
        active = true
    }
    func end() -> Bool {
        guard let queue,active else { return true }
        receiveLock.lock(); receiver = nil; receiveLock.unlock()
        active = false
        return AudioQueueStop(queue,true) == noErr
    }
    func refill() throws {
        if !ready && !active { try enqueue() }
    }
    func invalidate() {
        _ = end()
        if let queue { AudioQueueDispose(queue,true); self.queue = nil }
        buffers.removeAll()
    }
    deinit { invalidate() }
}

/// One complete take. Never downsample inside the realtime callback, on the
/// main thread or on the serial queue used to stop/start the next recording.
enum CapturedAudio: Sendable {
    case native48([Float])
    case model16([Float])
    var isEmpty: Bool {
        switch self { case .native48(let a), .model16(let a): return a.isEmpty }
    }
    func modelSamples() throws -> [Float] {
        switch self {
        case .native48(let samples): return try Downsample.to16k(samples)
        case .model16(let samples): return samples
        }
    }
}

protocol CaptureDriver: AnyObject {
    var route: MicRoute { get }
    var selectedID: AudioDeviceID { get }
    var name: String { get }
    var isRunning: Bool { get }
    func begin(_ take: TakeBuffer) throws
    func end() -> Bool
    func collect(cutoff: Double, keep: Bool, fallback: [Float], pressed:Double, first:Int?) -> CapturedAudio
    func refill() throws
    func invalidate()
}

private final class NativeInput: CaptureDriver {
    let route: MicRoute
    let selectedID: AudioDeviceID
    let name = "auhal48"
    private let input: HALInput
    var isRunning: Bool { input.isRunning }

    init(_ route: MicRoute, id: AudioDeviceID) throws {
        self.route = route; selectedID = id
        input = try HALInput(device:id)
    }

    func begin(_ take:TakeBuffer) throws {
        guard take.isOpen else { return }
        try input.start()
        take.attachMeter { [input] in input.snapshot() }
    }
    func end() -> Bool {
        input.stop()
        return !input.snapshot().error && !input.isRunning
    }
    func collect(cutoff:Double,keep:Bool,fallback:[Float],pressed:Double,first:Int?) -> CapturedAudio {
        guard keep else { input.discard(); return .native48([]) }
        let native = input.take(until:cutoff)
        let firstBuffer = native.firstCallback.map { millis($0-pressed) } ?? -1
        let firstSample = native.firstSample.map { millis($0-pressed) } ?? -1
        micLog.notice("auhal firstBufferMs=\(firstBuffer,privacy:.public) firstSampleMs=\(firstSample,privacy:.public) frames=\(native.frames,privacy:.public) drops=\(native.drops,privacy:.public)")
        return .native48(native.samples)
    }
    func refill() throws {}
    func invalidate() { input.invalidate() }
}

extension HardwareQueue: CaptureDriver {
    var name:String { "queue16" }
    var selectedID: AudioDeviceID { kAudioObjectUnknown } // The system queue follows the default.
    func collect(cutoff:Double,keep:Bool,fallback:[Float],pressed:Double,first:Int?) -> CapturedAudio {
        micLog.notice("queue firstBufferMs=\(first ?? -1,privacy:.public)")
        return .model16(keep ? fallback : [])
    }
}

final class Microphone: @unchecked Sendable {
    typealias Factory = (MicRoute, Bool) throws -> CaptureDriver
    typealias Completion = (Result<CapturedAudio,MimoError>) -> Void
    private let control = DispatchQueue(label:"io.github.kmckiy.mimo.audio",qos:.userInteractive)
    private let make: Factory
    private var hardware: CaptureDriver?   // control queue only
    private var current: TakeBuffer?       // main thread only
    var state:(count:Int,level:Float,error:Bool) { current?.snapshot() ?? (0,0,false) }
    var running:Bool { current != nil }

    init(factory: Factory? = nil) {
        make = factory ?? { route, fallback in
            if !fallback {
                let match = MicRoute.inputs().first { route == .system ? $0.isDefault : $0.route == route }
                guard let device = match else { throw MimoError.changedInput }
                // AUHAL checks the actual sample rate. Do not change any shared
                // device property, including the system input or its buffer size.
                do { return try NativeInput(route,id:device.id) }
                catch { micLog.notice("AUHAL unavailable for this format, preparing Audio Queue") }
            }
            return try HardwareQueue(route)
        }
    }

    private func invalidateDriver() {
        hardware?.invalidate()
        hardware = nil
    }
    private func setRoute(_ route:MicRoute, fallback:Bool = false) throws {
        if let h = hardware, !fallback, h.route == route {
            if route != .system || h.selectedID == kAudioObjectUnknown || h.selectedID == MicRoute.systemInputID {
                return
            }
        }
        invalidateDriver()
        let h = try make(route,fallback)
        hardware = h
        micLog.notice("input prepared route=\(route.logName,privacy:.public) backend=\(h.name,privacy:.public) idle=\(!h.isRunning,privacy:.public)")
    }
    func prepare(_ route:MicRoute) {
        guard current == nil, AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else { return }
        control.async { [self] in
            do { try setRoute(route) }
            catch { micLog.error("input preparation failed") }
        }
    }
    func start(_ route:MicRoute, at pressed:Double) {
        guard current == nil else { return }
        let take = TakeBuffer(pressed:pressed)
        current = take
        control.async { [self] in
            for fallback in [false,true] {
                guard take.isOpen else { return }
                do {
                    try setRoute(route,fallback:fallback)
                    guard take.isOpen, let h = hardware else { return }
                    let delay = millis(uptime()-pressed)
                    try h.begin(take)
                    let started = millis(uptime()-pressed)
                    micLog.notice("start backend=\(h.name,privacy:.public) dispatchMs=\(delay,privacy:.public) startedMs=\(started,privacy:.public)")
                    return
                } catch {
                    invalidateDriver()
                    if !take.isOpen { return }
                }
            }
            take.fail()
        }
    }
    /// Close immediately, then stop the hardware on its queue. A time-stamped
    /// trim also rejects frames queued after the physical key-up.
    func stop(at released:Double? = nil, completion:Completion? = nil) {
        guard let take = current else { completion?(.failure(.cancelled)); return }
        current = nil
        let stopTime = released ?? uptime()
        let hostNow = Double(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime())) / 1e9
        let uptimeNow = uptime()
        let deadline = hostNow - max(0, uptimeNow - stopTime)
        let pressedHost = hostNow - (uptimeNow - take.pressed)
        let (samples,first) = take.close()
        let cutoff = millis(uptime()-stopTime)
        control.async { [self] in
            guard let h = hardware else {
                completion?(take.snapshot().error ? .failure(.changedInput) : .success(.model16([])))
                return
            }
            let closed = h.end()
            let stopped = millis(uptime()-stopTime)
            let running = h.isRunning
            let failed = !closed || running || take.snapshot().error
            micLog.notice("stop backend=\(h.name,privacy:.public) running=\(running,privacy:.public) gateMs=\(cutoff,privacy:.public) stoppedMs=\(stopped,privacy:.public)")
            let audio = h.collect(cutoff:deadline,keep:completion != nil && !failed,
                                  fallback:samples,pressed:pressedHost,first:first)
            if failed { invalidateDriver() }
            else {
                do { try h.refill() } catch { invalidateDriver() }
            }
            completion?(failed ? .failure(.changedInput) : .success(audio))
        }
    }
    func invalidate() {
        stop()
        control.async { [self] in invalidateDriver() }
    }
    func shutdown() {
        stop()
        control.sync { invalidateDriver() }
    }
}
