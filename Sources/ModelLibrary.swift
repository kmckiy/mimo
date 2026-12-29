import Foundation
import Combine

/// Main-thread state for the status menu and the setup popover. Inference gets only
/// a snapshot of verified local directories. Discovery never makes a network request.
final class ModelLibrary: ObservableObject {
    struct Transfer: Equatable {
        let model:SpeechModel
        let isImport:Bool
        var fraction:Double = 0
        var stopping = false
    }
    enum Event {
        case scanned, installed(SpeechModel), cancelled, failed(ModelIssue), removed(SpeechModel)
    }
    @Published private(set) var ready = [SpeechModel:URL]()
    @Published private(set) var scanning = true
    @Published private(set) var transfer:Transfer?
    @Published private(set) var problem:ModelIssue?
    @Published private(set) var damaged = Set<SpeechModel>()
    var onEvent:((Event)->Void)?
    private let bundled:URL
    private let service:ModelInstaller?
    private let io = DispatchQueue(label:"io.github.kmckiy.mimo.models",qos:.utility)
    private var current:ModelTask?
    private var shuttingDown = false

    init(contents:URL = Bundle.main.bundleURL.appendingPathComponent("Contents"),
         root:URL = ModelFiles.directory, catalog:ModelCatalog? = nil, fetcher:ModelFetching = ModelHTTP()) {
        bundled = contents.appendingPathComponent("Resources/Models",isDirectory:true)
        if let manifest = catalog ?? (try? ModelCatalog.packaged(in:contents)) {
            service = ModelInstaller(catalog:manifest,root:root,fetcher:fetcher)
        } else {
            service = nil
            problem = .catalog
            scanning = false
        }
    }

    var busy:Bool { scanning || transfer != nil }
    var hasCatalog:Bool { service != nil }
    func size(_ model:SpeechModel, onDisk:Bool = false) -> String {
        guard let catalog = service?.catalog else { return "—" }
        return ModelCatalog.megabytes(onDisk ? catalog.space(model) : catalog.bytes(model))
    }
    func isLocal(_ model:SpeechModel) -> Bool { ready[model] != nil }
    func canRemove(_ model:SpeechModel) -> Bool {
        guard let dir = ready[model], let service else { return false }
        return dir == service.location(model)
    }
    func isPresent(_ model:SpeechModel) -> Bool {
        guard let url = ready[model], let service else { return false }
        return service.catalog[model].allSatisfy { ModelFiles.size(url.appendingPathComponent($0.path)) == $0.size }
    }
    func selectAvailable(_ preferred:SpeechModel) -> SpeechModel? {
        isLocal(preferred) ? preferred : SpeechModel.allCases.first(where:isLocal)
    }

    func scan() {
        guard !shuttingDown, current == nil else { return }
        guard let service else { onEvent?(.failed(.catalog)); return }
        scanning = true
        let task = ModelTask()
        current = task
        let bundle = bundled
        io.async { [weak self] in
            var available = [SpeechModel:URL]()
            var invalid = Set<SpeechModel>()
            for model in SpeechModel.allCases {
                for directory in [bundle.appendingPathComponent(model.rawValue,isDirectory:true),service.location(model)] {
                    if task.cancelled { return }
                    guard FileManager.default.fileExists(atPath:directory.path) else { continue }
                    do {
                        try ModelFiles.verify(directory,assets:service.catalog[model],task:task)
                        available[model] = directory
                        invalid.remove(model)
                        break
                    } catch { invalid.insert(model) }
                }
            }
            DispatchQueue.main.async { [weak self, available, invalid] in
                guard let self, self.current === task, !self.shuttingDown else { return }
                self.current = nil
                self.ready = available
                self.damaged = invalid
                self.scanning = false
                self.problem = nil
                self.onEvent?(.scanned)
            }
        }
    }

    @discardableResult
    func install(_ model:SpeechModel, from directory:URL? = nil) -> Bool {
        guard !busy, !shuttingDown, !isLocal(model), let service else { return false }
        let task = ModelTask()
        current = task
        problem = nil
        transfer = Transfer(model:model,isImport:directory != nil)
        io.async { [weak self] in
            let progress = ProgressRelay { [weak self] fraction in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.current === task, self.transfer?.stopping == false else { return }
                    self.transfer?.fraction = fraction
                }
            }
            let result = Result {
                try service.install(model,from:directory,task:task,progress:progress.submit)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.current === task, !self.shuttingDown else { return }
                self.current = nil
                self.transfer = nil
                switch result {
                case let .success(dir):
                    self.ready[model] = dir
                    self.damaged.remove(model)
                    self.onEvent?(.installed(model))
                case let .failure(error):
                    let reason = error as? ModelIssue ?? .disk
                    if reason == .cancelled { self.onEvent?(.cancelled); return }
                    self.problem = reason
                    self.onEvent?(.failed(reason))
                }
            }
        }
        return true
    }
    func cancel() {
        guard transfer != nil else { return }
        transfer?.stopping = true
        current?.cancel()
    }
    func clearIssue() { if hasCatalog { problem = nil } }
    func shutdown() {
        shuttingDown = true
        current?.cancel()
    }

    /// The caller confirms the selection and only allows this while dictation is idle.
    func remove(_ model:SpeechModel) throws {
        guard !busy, canRemove(model), let url = ready[model] else { throw ModelIssue.unsafe }
        try ModelFiles.checkDirectory(url,create:true)
        try FileManager.default.trashItem(at:url,resultingItemURL:nil)
        ready.removeValue(forKey:model)
        onEvent?(.removed(model))
    }
}

/// Keep UI work independent of URLSession packet size.
private final class ProgressRelay {
    private let lock = NSLock()
    private var last = -Double.infinity
    private let send:(Double)->Void
    init(_ send:@escaping (Double)->Void) { self.send = send }
    func submit(_ value:Double) {
        lock.withLock {
            let time = ProcessInfo.processInfo.systemUptime
            if value >= 1 || time-last >= 0.1 {
                last = time
                send(value)
            }
        }
    }
}

extension ModelLibrary {
    static func importSource(_ url:URL,model:SpeechModel) -> URL {
        let directory = url.resolvingSymlinksInPath()
        if directory.pathExtension.lowercased() == "app" {
            return directory.appendingPathComponent("Contents/Resources/Models/"+model.rawValue,isDirectory:true)
        }
        let nested = directory.appendingPathComponent(model.rawValue,isDirectory:true)
        if FileManager.default.fileExists(atPath:nested.path) { return nested }
        return directory
    }
}
