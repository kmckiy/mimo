import Foundation
import CoreAudio

/// Exercise the production routing and queue lifecycle without opening any I/O
/// device, synthesizing a keystroke or using the general clipboard.
enum CaptureChecks {
    final class Probe: CaptureDriver {
        let route:MicRoute = .builtIn
        let selectedID:AudioDeviceID = 5
        let name:String
        var isRunning=false
        var failStart=false
        var started=DispatchSemaphore(value:0)
        var stopped=DispatchSemaphore(value:0)
        var collected=DispatchSemaphore(value:0)
        var counters=[String]()
        var deadlines=[Double]()
        var keepFlags=[Bool]()
        let holdStart = DispatchSemaphore(value:0)
        var waitForRelease=false
        init(_ name:String) { self.name=name }
        func begin(_ take:TakeBuffer) throws {
            counters.append("start")
            if failStart { throw MimoError.changedInput }
            isRunning=true
            if name == "queue16" {
                _ = [Float](repeating:0.1,count:320).withUnsafeBufferPointer(take.append)
            } else {
                take.attachMeter { (960,0.22,false) }
            }
            started.signal()
            if waitForRelease { _ = holdStart.wait(timeout:.now()+2) }
        }
        func end()->Bool {
            counters.append("stop")
            isRunning=false
            stopped.signal()
            return true
        }
        func collect(cutoff:Double,keep:Bool,fallback:[Float],pressed:Double,first:Int?) -> CapturedAudio {
            counters.append(isRunning ? "active" : "stopped")
            keepFlags.append(keep)
            deadlines.append(cutoff)
            defer { collected.signal() }
            if !keep {return .model16([])}
            if name == "queue16" {return .model16(fallback)}
            return .native48([Float](repeating:0.1,count:960))
        }
        func refill() throws {}
        func invalidate() {counters.append("invalidate"); isRunning=false}
    }
    static func run(_ check:(Bool,String)->Void) throws {
        func wait(_ sem:DispatchSemaphore,_ step:String) {
            check(sem.wait(timeout:.now()+3) == .success,step)
        }
        let native=Probe("auhal48")
        let mic=Microphone { _,_ in native }
        check(!mic.running && !native.isRunning,"input off while idle")
        mic.start(.builtIn,at:ProcessInfo.processInfo.systemUptime)
        wait(native.started,"start on key down")
        check(mic.state.count == 960 && mic.state.level > 0,"native meter does not require the entire recording")
        var result: Result<CapturedAudio,MimoError>?
        let ready=DispatchSemaphore(value:0)
        let release=ProcessInfo.processInfo.systemUptime
        let cutoff=Double(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime()))/1e9
        mic.stop(at:release) { result=$0;ready.signal() }
        check(!mic.running,"gate closed before return")
        wait(ready,"native take available")
        check(!native.isRunning && native.counters == ["start","stop","stopped"],"device stopped before conversion")
        check(abs(native.deadlines[0]-cutoff)<0.02,"release timestamp reaches native backend")
        let samples = try result!.get().modelSamples()
        check(samples.count == 320,"native 48 kHz sent to model at 16 kHz")
        mic.start(.builtIn,at:ProcessInfo.processInfo.systemUptime)
        wait(native.started,"reuse input on second press")
        mic.stop()
        mic.shutdown()
        check(native.keepFlags == [true,false] && !native.isRunning,"cancel discards second recording, shutdown stops hardware")

        let delayed=Probe("auhal48")
        delayed.waitForRelease=true
        let pending=Microphone { _,_ in delayed }
        pending.start(.builtIn,at:ProcessInfo.processInfo.systemUptime)
        wait(delayed.started,"begin while driver is starting")
        pending.stop()
        check(!pending.running,"early release cannot leave logical gate open")
        delayed.holdStart.signal()
        pending.shutdown()
        check(delayed.keepFlags == [false] && !delayed.isRunning,"hardware off after start / cancel race")

        let broken=Probe("auhal48")
        broken.failStart=true
        let queue=Probe("queue16")
        let compatible=Microphone { _,backup in backup ? queue : broken }
        compatible.start(.builtIn,at:ProcessInfo.processInfo.systemUptime)
        wait(queue.started,"audio queue opens on native failure")
        let delivered=DispatchSemaphore(value:0)
        compatible.stop { result=$0; delivered.signal() }
        wait(delivered,"backup completes")
        compatible.shutdown()
        check(broken.counters == ["start","invalidate"],"broken input explicitly invalidated")
        let backup = try result!.get().modelSamples()
        check(backup.count==320 && backup.first==0.1,"fallback samples never resampled twice")
        check(!queue.isRunning,"fallback input stopped")
        let failure = Microphone { _,_ in throw MimoError.changedInput }
        let done=DispatchSemaphore(value:0)
        failure.start(.builtIn,at:ProcessInfo.processInfo.systemUptime)
        let end = Date().addingTimeInterval(1)
        while !failure.state.error && Date()<end { Thread.sleep(forTimeInterval:0.001) }
        failure.stop { result=$0;done.signal() }
        wait(done,"missing input returns without hanging")
        failure.shutdown()
        if case .failure(.changedInput)? = result { check(true,"missing device does not silently select another input") }
        else { check(false,"missing device must report failure") }
    }
}
