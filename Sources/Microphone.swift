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
        let uid: String
        let name: String
        let builtIn: Bool
        let isDefault: Bool
        let bluetooth: Bool
        var route: MicRoute { builtIn ? .builtIn : .device(uid) }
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
        let defaultInput = number(system,kAudioHardwarePropertyDefaultInputDevice)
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
            items.append(Device(uid:uid,name:name,builtIn:t == kAudioDeviceTransportTypeBuiltIn,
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
    let pressed: Double
    init(pressed:Double) { self.pressed = pressed; data.reserveCapacity(PCM.rate*8) }
    var isOpen:Bool { lock.lock(); defer { lock.unlock() }; return accepting }
    func fail() { lock.lock(); failure = true; lock.unlock() }
    func snapshot() -> (count:Int,level:Float,error:Bool) {
        lock.lock(); defer { lock.unlock() }
        return (data.count,peak,failure)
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
        accepting = false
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

final class Microphone: @unchecked Sendable {
    private let control = DispatchQueue(label:"io.github.kmckiy.mimo.audio",qos:.userInteractive)
    private var hardware: HardwareQueue?     // control queue only
    private var current: TakeBuffer?         // main thread only
    var state:(count:Int,level:Float,error:Bool) { current?.snapshot() ?? (0,0,false) }
    var running:Bool { current != nil }
    private func setRoute(_ route:MicRoute) throws {
        if hardware?.route == route { return }
        hardware?.invalidate(); hardware = nil
        hardware = try HardwareQueue(route)
        let idle = hardware?.isRunning == false
        micLog.notice("input prepared route=\(route.logName,privacy:.public) idle=\(idle,privacy:.public)")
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
            guard take.isOpen else { return }
            for _ in 0..<2 {
                do {
                    try setRoute(route)
                    guard take.isOpen else { return }
                    let delay = millis(uptime()-pressed)
                    try hardware?.begin(take)
                    let started = millis(uptime()-pressed)
                    micLog.notice("start dispatchMs=\(delay,privacy:.public) startedMs=\(started,privacy:.public)")
                    return
                } catch {
                    hardware?.invalidate(); hardware = nil
                    if !take.isOpen { return }
                }
            }
            take.fail()
        }
    }
    @discardableResult
    func stop(at released:Double? = nil) -> [Float] {
        guard let take = current else { return [] }
        current = nil
        let stopTime = released ?? uptime()
        let (samples,first) = take.close()
        let cutoff = millis(uptime()-stopTime)
        control.async { [self] in
            let closed = hardware?.end() ?? true
            let stopped = millis(uptime()-stopTime)
            let running = hardware?.isRunning == true
            micLog.notice("stop running=\(running,privacy:.public) firstBufferMs=\(first ?? -1,privacy:.public) gateMs=\(cutoff,privacy:.public) stoppedMs=\(stopped,privacy:.public)")
            if !closed || running { hardware?.invalidate(); hardware = nil }
            do { try hardware?.refill() } catch { hardware?.invalidate(); hardware = nil }
        }
        return samples
    }
    func invalidate() {
        stop()
        control.async { [self] in hardware?.invalidate(); hardware = nil }
    }
    func shutdown() {
        stop()
        control.sync { hardware?.invalidate(); hardware = nil }
    }
}
