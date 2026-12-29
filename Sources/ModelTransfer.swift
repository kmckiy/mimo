import Foundation
import Darwin

/// Only called on explicit install, never from the recognition path.
/// Partial files live in a private work directory on the destination volume.
protocol ModelFetching {
    func fetch(_ asset:ModelAsset, into file:URL, task:ModelTask, progress:@escaping (Int64)->Void) throws
}

struct ModelHTTP: ModelFetching {
    let configuration: () -> URLSessionConfiguration
    init(configuration:@escaping () -> URLSessionConfiguration = { .ephemeral }) {
        self.configuration = configuration
    }
    func fetch(_ asset:ModelAsset, into file:URL, task:ModelTask, progress:@escaping (Int64)->Void) throws {
        try task.check()
        let existing = ModelFiles.size(file) ?? 0
        if existing == asset.downloadSize { progress(existing); return }
        let offset = existing < asset.downloadSize ? existing : 0
        do {
            try Response(file,asset.downloadSize,offset,progress).start(asset.url,configuration(),task)
        } catch ModelIssue.invalid where offset > 0 {
            // Some servers reject byte ranges. Restart only this file.
            try task.check()
            try Response(file,asset.downloadSize,0,progress).start(asset.url,configuration(),task)
        }
    }

    /// The delegate queue is serial. No chunks are retained in memory after being written.
    private final class Response:NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let url:URL
        private let expected:Int64
        private let offset:Int64
        private let report:(Int64)->Void
        private let done = DispatchSemaphore(value:0)
        private var output:FileHandle?
        private var written:Int64 = 0
        private var error:ModelIssue?
        init(_ url:URL,_ expected:Int64,_ offset:Int64,_ report:@escaping (Int64)->Void) {
            self.url = url; self.expected = expected; self.offset = offset; self.report = report
        }
        func start(_ remote:URL,_ config:URLSessionConfiguration,_ task:ModelTask) throws {
            guard ModelCatalog.allows(remote,redirect:false) else { throw ModelIssue.catalog }
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 3600
            let session = URLSession(configuration:config,delegate:self,delegateQueue:nil)
            defer { session.invalidateAndCancel(); try? task.register(nil) }
            var req = URLRequest(url:remote,cachePolicy:.reloadIgnoringLocalCacheData)
            req.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            if offset > 0 { req.setValue("bytes=\(offset)-",forHTTPHeaderField:"Range") }
            let request = session.dataTask(with:req)
            try task.register(request)
            request.resume()
            done.wait()
            try task.check()
            if let error { throw error }
            guard written == expected else { throw ModelIssue.network }
        }
        func urlSession(_ session:URLSession, task:URLSessionTask,
                        willPerformHTTPRedirection response:HTTPURLResponse, newRequest request:URLRequest,
                        completionHandler:@escaping (URLRequest?)->Void) {
            guard ModelCatalog.allows(request.url,redirect:true) else {
                error = .invalid
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
        func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive response:URLResponse,
                        completionHandler:@escaping (URLSession.ResponseDisposition)->Void) {
            guard error == nil, let http = response as? HTTPURLResponse,
                  ModelCatalog.allows(http.url,redirect:true) else {
                error = .invalid; completionHandler(.cancel); return
            }
            let append:Bool
            switch http.statusCode {
            case 206 where offset > 0:
                guard http.value(forHTTPHeaderField:"Content-Range") == "bytes \(offset)-\(expected-1)/\(expected)",
                      ModelFiles.size(url) == offset else {
                    error = .invalid; completionHandler(.cancel); return
                }
                append = true
            case 200: append = false
            case 416: error = .invalid; completionHandler(.cancel); return
            default: error = .network; completionHandler(.cancel); return
            }
            written = append ? offset : 0
            if response.expectedContentLength >= 0 && response.expectedContentLength != expected-written {
                error = .invalid; completionHandler(.cancel); return
            }
            do { output = try ModelFiles.file(url,write:true,append:append) }
            catch { self.error = error as? ModelIssue ?? .disk; completionHandler(.cancel); return }
            report(written)
            completionHandler(.allow)
        }
        func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
            guard error == nil, let output else { return }
            guard Int64(data.count) <= expected-written else { error = .invalid; dataTask.cancel(); return }
            do {
                try output.write(contentsOf:data)
                written += Int64(data.count)
                report(written)
            } catch {
                self.error = (error as NSError).code == NSFileWriteOutOfSpaceError ? .space : .disk
                dataTask.cancel()
            }
        }
        func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError failure:Error?) {
            defer { done.signal() }
            do { try output?.close() } catch { self.error = .disk }
            if failure != nil && error == nil { error = .network }
        }
    }
}

struct ModelInstaller {
    let catalog: ModelCatalog
    let root: URL
    var fetcher:ModelFetching = ModelHTTP()

    func location(_ model:SpeechModel) -> URL { root.appendingPathComponent(model.rawValue,isDirectory:true) }

    /// Keep a verified installation intact across cancellation, invalid files and interrupted updates.
    /// No arbitrary archive is expanded, and only manifest-listed data can enter the final directory.
    func install(_ model:SpeechModel, from local:URL? = nil, task:ModelTask,
                 progress:@escaping (Double)->Void) throws -> URL {
        try task.check()
        try ModelFiles.checkDirectory(root,create:true)
        let destination = location(model)
        let partial = root.appendingPathComponent(".partial-"+model.rawValue,isDirectory:true)
        let stage = root.appendingPathComponent(".install-"+UUID().uuidString,isDirectory:true)
        let entries = catalog[model]
        guard !entries.isEmpty else { throw ModelIssue.catalog }
        try ModelFiles.checkDirectory(stage,create:true)
        defer { try? FileManager.default.removeItem(at:stage) }
        if local == nil { try ModelFiles.checkDirectory(partial,create:true) }
        if let source = local { try ModelFiles.checkDirectory(source,create:false) }
        let expected = Double(local == nil ? catalog.bytes(model) : catalog.space(model))
        var complete:Int64 = 0
        do {
            for asset in entries {
                try task.check()
                let target = stage.appendingPathComponent(asset.path)
                try ModelFiles.checkDirectory(target.deletingLastPathComponent(),create:true)
                if let source = local {
                    let file = source.appendingPathComponent(asset.path)
                    guard ModelFiles.size(file) == asset.size else { throw ModelIssue.notFound }
                    try ModelFiles.verify(file,bytes:asset.size,digest:asset.sha256,task:task)
                    try FileManager.default.copyItem(at:file,to:target)
                    try ModelFiles.verify(target,bytes:asset.size,digest:asset.sha256,task:task)
                    complete += asset.size
                } else {
                    let wire = partial.appendingPathComponent(asset.downloadHash)
                    let base = complete
                    // A fixed SHA-256 key lets a subsequent manual retry reuse complete files
                    // and continue a partially transferred file. Cancellation discards them.
                    let needed = max(0,asset.downloadSize - (ModelFiles.size(wire) ?? 0)) +
                        (asset.gzipSize == nil ? 0 : asset.size)
                    // ImportantUsage may report zero for a restricted account even with free space.
                    if let attributes = try? FileManager.default.attributesOfFileSystem(forPath:root.path),
                       let free = attributes[.systemFreeSize] as? NSNumber,
                       free.int64Value < needed + 4_194_304 { throw ModelIssue.space }
                    do {
                        try fetcher.fetch(asset,into:wire,task:task) { bytes in
                            progress(min(0.99,Double(base+bytes)/expected))
                        }
                        try ModelFiles.verify(wire,bytes:asset.downloadSize,digest:asset.downloadHash,task:task)
                        if asset.gzipSize != nil {
                            try ModelFiles.expand(wire,to:target,limit:asset.size,task:task)
                            try ModelFiles.verify(target,bytes:asset.size,digest:asset.sha256,task:task)
                        } else {
                            // Source and destination are on the same volume. A hard link avoids
                            // needing twice the space and preserves completed parts until commit.
                            try FileManager.default.linkItem(at:wire,to:target)
                        }
                    } catch ModelIssue.invalid {
                        try? FileManager.default.removeItem(at:wire)
                        throw ModelIssue.invalid
                    }
                    complete += asset.downloadSize
                }
                progress(min(0.99,Double(complete)/expected))
            }
            try task.check()
            if FileManager.default.fileExists(atPath:destination.path) {
                try ModelFiles.checkDirectory(destination,create:true)
                guard renamex_np(stage.path,destination.path,UInt32(RENAME_SWAP)) == 0 else { throw ModelIssue.disk }
            } else {
                guard renamex_np(stage.path,destination.path,UInt32(RENAME_EXCL)) == 0 else { throw ModelIssue.disk }
            }
            try? FileManager.default.removeItem(at:partial)
            progress(1)
            return destination
        } catch {
            if task.cancelled {
                if local == nil { try? FileManager.default.removeItem(at:partial) }
                throw ModelIssue.cancelled
            }
            throw error
        }
    }
}
