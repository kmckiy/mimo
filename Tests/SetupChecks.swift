import AppKit
import AVFoundation

/// Optional GUI smoke test. No permission request, actual key, microphone,
/// network, paste or personal settings are involved.
enum SetupChecks {
    private final class FakeNetwork: ModelFetching {
        private(set) var requests = [String]()
        var fail = false
        func fetch(_ asset:ModelAsset,into url:URL,task:ModelTask,progress:@escaping (Int64)->Void) throws {
            requests.append(asset.model)
            if fail { throw ModelIssue.network }
            try Data("local-weights".utf8).write(to:url)
            progress(asset.downloadSize)
        }
    }

    static func run(_ check:(Bool,String)->Void) throws {
        func wait(_ done:()->Bool) -> Bool {
            let end = Date().addingTimeInterval(4)
            while !done() && end.timeIntervalSinceNow > 0 { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
            return done()
        }
        let controller = AppController()
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/intro-"+UUID().uuidString,isDirectory:true)
        let network = FakeNetwork()
        let catalog = try ModelChecks.catalog(SpeechModel.allCases.map { ModelChecks.sample($0) })
        let models = ModelLibrary(contents:root,root:root.appendingPathComponent("models"),catalog:catalog,fetcher:network)
        let view = controller.guide
        defer {
            view.dismiss()
            controller.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification))
            NSStatusBar.system.removeStatusItem(controller.status)
            try? FileManager.default.removeItem(at:root)
        }
        controller.setupTestLibrary(models)
        check(wait { !models.busy } && models.ready.isEmpty && network.requests.isEmpty,"new install is silent and has no models")
        controller.status.button?.image = Brand.template()
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        controller.showSetup()
        check(wait { view.visible } && view.page == .models && view.selected == .tiny,"new user can open the model chooser")
        view.choose(.whisper)
        check(network.requests.isEmpty,"highlighting a model never starts a download")
        network.fail = true
        view.advance()
        check(wait { !models.busy } && view.page == .models && models.problem == .network,
              "failed download stays on the first step")
        view.choose(.tiny)
        network.fail = false
        view.advance()
        check(wait { view.page == .permissions } && models.ready.count == 1 &&
              controller.model == .tiny && network.requests == ["whisper","tiny"],
              "chosen model alone becomes active after verification")
        view.simulatedAccess = (.denied,false,false)
        view.advance()
        check(view.page == .permissions,"microphone denial cannot start a practice take")
        view.simulatedAccess = (.authorized,false,false)
        view.advance()
        check(view.trying && !controller.automatic && view.key == .defaultKey,
              "manual paste works without granting control of the Mac")
        controller.simulatedGuideResult(.success("Уже еду."))
        check(view.practice == .text("Уже еду.") && controller.last == nil &&
              controller.history.entries.isEmpty,"practice never changes history or the last phrase")
        controller.simulatedGuideResult(.failure(MimoError.unconfirmed))
        check(view.practice == .issue(MimoError.unconfirmed.localizedDescription),
              "unconfirmed trial stays in the guide")
        view.move(.permissions)
        check(view.practice == .empty,"moving back clears practice text")
        controller.setAutomatic(true)
        view.simulatedAccess = (.authorized,false,true)
        view.advance()
        check(view.trying && view.usingPaste && view.limited,"honour permission limited to selected apps")
        controller.simulatedGuideResult(nil)
        view.dismiss()
        check(wait { !view.visible } && view.practice == .empty && controller.phase == .idle &&
              controller.last == nil && controller.history.entries.isEmpty,"dismissing during recognition cancels the private trial")
        controller.showSetup()
        check(wait { view.visible } && view.page == .permissions,"reopen at permissions after installing a model")
        view.simulatedAccess = (.authorized,true,false)
        view.advance()
        check(view.trying && view.canPost,"automatic paste ready")
        view.advance()
        check(wait { !view.visible } && !controller.setupIncomplete,"finish marks only a completed guide")
        controller.showSetup(preferred:.parakeet,manage:true,verifier:true)
        check(wait { view.visible } && view.verifierOnly,"explicit verifier download is separate")
        view.advance()
        check(wait { !models.busy && !view.visible } && models.ready.count == 2 && controller.model == .tiny,
              "adding Parakeet as verifier leaves Tiny active")
        let menu = NSMenu(title:"mimo")
        controller.redraw(menu)
        check(menu.items.contains(where:{ $0.title == "Как пользоваться mimo…" }),"guide remains available after completion")
        controller.showSetup(restart:true)
        check(wait { view.visible } && view.page == .models,"restart reopens the first step")
    }
}
