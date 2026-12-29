import Foundation
import CryptoKit

/// Only fixed synthetic bytes reach these transfers. Never contact an external service in unit tests.
enum ModelChecks {
    private static let data = Data("local-weights".utf8)
    private static let packed = Data(base64Encoded:"H4sIAAAAAAAC/8vJT07M0S1PzUzPKCkGADjgcmkNAAAA")!
    private static func digest(_ value:Data) -> String {
        SHA256.hash(data:value).map { String(format:"%02x",$0) }.joined()
    }
    static func sample(_ model:SpeechModel, path:String = "file.bin", gzip:Bool = false,
                       address:String = "https://huggingface.co/speech/file") -> ModelAsset {
        ModelAsset(model:model.rawValue,path:path,url:URL(string:address)!,size:Int64(data.count),
                   sha256:digest(data),gzipSize:gzip ? Int64(packed.count) : nil,
                   gzipSHA256:gzip ? digest(packed) : nil)
    }
    static func catalog(_ items:[ModelAsset]) throws -> ModelCatalog {
        try ModelCatalog(data:JSONEncoder().encode(items))
    }
    private final class Fetch:ModelFetching {
        var requests = [String]()
        var invalid = false
        var abort = false
        var offline = false
        func fetch(_ asset:ModelAsset,into url:URL,task:ModelTask,progress:@escaping (Int64)->Void) throws {
            requests.append(asset.model)
            if offline { throw ModelIssue.network }
            let bytes = asset.gzipSize == nil ? data : packed
            try (invalid ? Data(repeating:1,count:bytes.count) : bytes).write(to:url)
            if abort { task.cancel() }
            progress(Int64(bytes.count))
        }
    }

    private final class Fixture: URLProtocol, @unchecked Sendable {
        override class func canInit(with request:URLRequest) -> Bool { true }
        override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, let client else { return }
            var code = 200
            var body = ModelChecks.data
            var headers = [String:String]()
            let partial = request.value(forHTTPHeaderField:"Range") == "bytes=4-"
            switch url.lastPathComponent {
            case "resume":
                if partial {
                    code = 206; body = body.dropFirst(4)
                    headers["Content-Range"] = "bytes 4-12/13"
                } else { code = 404 }
            case "badrange":
                if partial { code = 206; headers["Content-Range"] = "bytes 8-12/13" }
            case "restart": break // a server that ignores Range
            case "broken": code = 502
            case "excess": body.append(33)
            case "incomplete": body = body.prefix(4)
            default: code = 404
            }
            guard request.value(forHTTPHeaderField:"Cookie") == nil, request.httpMethod == "GET" else {
                client.urlProtocol(self,didFailWithError:ModelIssue.unsafe); return
            }
            let response = HTTPURLResponse(url:url,statusCode:code,httpVersion:"HTTP/1.1",headerFields:headers)!
            client.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client.urlProtocol(self,didLoad:body)
            client.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    static func run(_ check:(Bool,String)->Void) throws {
        let cwd = URL(fileURLWithPath:FileManager.default.currentDirectoryPath,isDirectory:true)
        let suite = cwd.appendingPathComponent(".build/models-test-"+UUID().uuidString,isDirectory:true)
        let installed = suite.appendingPathComponent("Models",isDirectory:true)
        let source = suite.appendingPathComponent("Import.app/Contents/Resources/Models",isDirectory:true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at:suite) }
        let real = try ModelCatalog(data:Data(contentsOf:cwd.appendingPathComponent(".build/ModelCatalog.json")))
        check(real[.tiny].count == 2 && real[.parakeet].count == 21 && real[.whisper].count == 1,
              "shipped catalog describes all 24 assets")
        check(real.bytes(.tiny) == 35_337_796 && real.space(.tiny) == 40_461_808 &&
              real.bytes(.parakeet) == 483_105_645 && real.bytes(.whisper) == 574_041_195,
              "download sizes account for gzip and installed sizes")
        let fixture = [sample(.tiny,gzip:true),sample(.parakeet,path:"Decoder.mlmodelc/weights/weight.bin"),sample(.whisper)]
        let manifest = try catalog(fixture)
        for bad in ["../other","/Users/file",".dot/file", "a//b","a/../b","file%00", ""] {
            check((try? catalog(fixture+[sample(.tiny,path:bad)])) == nil,"reject unsafe local model path")
        }
        check((try? catalog(fixture+[fixture[0]])) == nil,"no duplicate model paths")
        check((try? catalog(Array(fixture.prefix(2)))) == nil,"require all supported engines")
        for remote in ["https://huggingface.co.evil.example/a", "file:///tmp/test", "http://huggingface.co/model",
                       "https://user@huggingface.co/model","https://example.com/","https://raw.githubusercontent.com:4000/"] {
            check(!ModelCatalog.allows(URL(string:remote),redirect:true),"reject non-model redirect")
        }
        check(ModelCatalog.allows(URL(string:"https://us.aws.cdn.hf.co/file"),redirect:true) &&
              !ModelCatalog.allows(URL(string:"https://us.aws.cdn.hf.co/file"),redirect:false),"approved model CDN redirects")
        let fetcher = Fetch()
        let store = ModelInstaller(catalog:manifest,root:installed,fetcher:fetcher)
        var last = 0.0
        let tiny = try store.install(.tiny,task:ModelTask()) { last = $0 }
        let tinyFile = tiny.appendingPathComponent("file.bin")
        let bytes = try Data(contentsOf:tinyFile)
        check(bytes == data && last == 1 && fetcher.requests == ["tiny"],"download and expand only the explicitly selected model")
        check(!fm.fileExists(atPath:store.location(.parakeet).path),"no hidden Parakeet download")
        fetcher.invalid = true
        do {
            _ = try store.install(.tiny,task:ModelTask()) { _ in }
            check(false,"reject mismatched SHA-256")
        } catch { check(error as? ModelIssue == .invalid,"reject same-size corruption before decoding") }
        let after = try Data(contentsOf:tinyFile)
        check(after == bytes,"failed update preserved installed model")
        fetcher.invalid = false
        fetcher.abort = true
        do {
            _ = try store.install(.whisper,task:ModelTask()) { _ in }
            check(false,"cancellation detected")
        } catch { check(error as? ModelIssue == .cancelled,"cancel an in-flight install") }
        check(!fm.fileExists(atPath:store.location(.whisper).path) &&
              !fm.fileExists(atPath:installed.appendingPathComponent(".partial-whisper").path),
              "cancel discards all partial data")
        fetcher.abort = false
        fetcher.offline = true
        do {
            _ = try store.install(.whisper,task:ModelTask()) { _ in }
            check(false,"report unavailable network")
        } catch { check(error as? ModelIssue == .network,"offline failure is actionable") }
        let beforeImport = fetcher.requests.count
        let original = source.appendingPathComponent("parakeet",isDirectory:true)
        let input = original.appendingPathComponent(fixture[1].path)
        try fm.createDirectory(at:input.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:input)
        let app = suite.appendingPathComponent("Import.app",isDirectory:true)
        check(ModelLibrary.importSource(app,model:.parakeet).standardizedFileURL == original.standardizedFileURL &&
              ModelLibrary.importSource(source,model:.parakeet).standardizedFileURL == original.standardizedFileURL,
              "legacy app and model directories import the selected data")
        let para = try store.install(.parakeet,from:original,task:ModelTask()) { _ in }
        try ModelFiles.verify(para,assets:manifest[.parakeet])
        check(fetcher.requests.count == beforeImport,"legacy import is offline")
        try Data([0]).write(to:input)
        check((try? store.install(.parakeet,from:original,task:ModelTask()) { _ in }) == nil,"damaged import rejected")
        try ModelFiles.verify(para,assets:manifest[.parakeet])
        let bait = suite.appendingPathComponent("link")
        try fm.createSymbolicLink(at:bait,withDestinationURL:tinyFile)
        check((try? ModelFiles.file(bait,write:true)) == nil,"never follow download symlinks")
        let hard = suite.appendingPathComponent("hard")
        try fm.linkItem(at:tinyFile,to:hard)
        check((try? ModelFiles.file(hard,write:true)) == nil,"refuse to overwrite hardlinked files")
        try fm.removeItem(at:hard)
        let second = try store.install(.tiny,from:tiny,task:ModelTask()) { _ in }
        check(second == tiny && (try? Data(contentsOf:tinyFile)) == data,"verified replacement is atomic")
        try Data(repeating:0,count:data.count).write(to:tinyFile)
        check((try? ModelFiles.verify(tiny,assets:manifest[.tiny])) == nil,"detect same-size corruption on relaunch")
        let library = ModelLibrary(contents:suite,root:installed,catalog:manifest,fetcher:fetcher)
        func wait(_ test:()->Bool) -> Bool {
            let end = Date().addingTimeInterval(4)
            while !test() && end.timeIntervalSinceNow > 0 { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
            return test()
        }
        library.scan()
        check(wait { !library.scanning } && library.damaged == [.tiny] && library.isLocal(.parakeet) &&
              library.selectAvailable(.tiny) == .parakeet,"ignore corrupt model and preserve remaining engines")
        check(library.canRemove(.parakeet) && library.isPresent(.parakeet) && !library.canRemove(.whisper) &&
              fetcher.requests.count == beforeImport,"discovery is local only and ignores partial folders")
        fetcher.offline = false
        check(library.install(.whisper) && !library.install(.tiny),"only one transfer at a time")
        check(wait { !library.busy } && library.isLocal(.whisper),"verified transfer appears in installed model list")
        let full = ModelLibrary(contents:app.appendingPathComponent("Contents"),root:suite.appendingPathComponent("empty"),
                                catalog:manifest,fetcher:fetcher)
        try data.write(to:input)
        full.scan()
        check(wait { !full.busy } && full.isLocal(.parakeet) && !full.canRemove(.parakeet),
              "bundled offline model is usable but signed resources cannot be removed")
        let http = ModelHTTP {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Fixture.self]
            return config
        }
        for kind in ["resume","restart","badrange","broken","incomplete","excess"] {
            let file = suite.appendingPathComponent(kind)
            let asset = sample(.whisper,address:"https://huggingface.co/test/"+kind)
            if ["resume","restart","badrange"].contains(kind) { try data.prefix(4).write(to:file) }
            let result = Result { try http.fetch(asset,into:file,task:ModelTask()) { _ in } }
            switch result {
            case .success:
                check((try? Data(contentsOf:file)) == data,"HTTP download / safe resume: "+kind)
            case let .failure(error):
                check(["broken","incomplete","excess"].contains(kind) && error is ModelIssue,
                      "HTTP failures cannot install: "+kind)
            }
        }
        let standalone = Recognition(modelsForTesting:[.tiny:tiny]) { pass,_,_,_ in
            if pass != .primary { throw MimoError.missing }
            return ""
        }
        var utterance = [Float]()
        for i in 0..<8000 { utterance.append(Float(sin(Double(i)/10)) * (i%480 < 160 ? 0.08 : 0.02)) }
        do {
            _ = try standalone.run(samples:utterance,model:.tiny,language:"ru")
            check(false,"no verifier means no unsafe automatic insert")
        } catch { check(error as? MimoError == .noVerifier,"Tiny alone never launches or downloads a missing verifier") }
    }
}
