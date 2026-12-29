import Foundation
import CryptoKit
import Darwin
import zlib

enum ModelIssue: Error, Equatable, LocalizedError {
    case catalog, network, invalid, disk, unsafe, cancelled, notFound, space, busy
    var errorDescription: String? {
        switch self {
        case .catalog: return "Список моделей повреждён. Переустановите mimo."
        case .network: return "Нет связи с сервером. Проверьте сеть и повторите загрузку."
        case .invalid: return "Файл не прошёл проверку. Загрузите модель ещё раз."
        case .disk: return "Не удалось записать модель. Проверьте доступ к папке и свободное место."
        case .unsafe: return "Не удалось безопасно открыть папку модели."
        case .cancelled: return "Загрузка отменена."
        case .notFound: return "В этой папке нет нужной модели."
        case .space: return "Для установки недостаточно места на диске."
        case .busy: return "Установка уже выполняется."
        }
    }
}

struct ModelAsset: Codable, Sendable {
    let model: String
    let path: String
    let url: URL
    let size: Int64
    let sha256: String
    let gzipSize: Int64?
    let gzipSHA256: String?
    var downloadSize: Int64 { gzipSize ?? size }
    var downloadHash: String { gzipSHA256 ?? sha256 }
}

/// Packaged alongside the signed helpers. A server never supplies paths, code or a new catalog.
struct ModelCatalog: Sendable {
    private let records: [SpeechModel:[ModelAsset]]
    init(data: Data) throws {
        guard let items = try? JSONDecoder().decode([ModelAsset].self,from:data) else { throw ModelIssue.catalog }
        var groups = [SpeechModel:[ModelAsset]]()
        var names = Set<String>()
        func validDigest(_ text:String) -> Bool {
            text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        for item in items {
            let parts = item.path.components(separatedBy:"/")
            guard let m = SpeechModel(rawValue:item.model),
                  !parts.isEmpty, parts.count < 8,
                  parts.allSatisfy({ part in
                      !part.isEmpty && !part.hasPrefix(".") && part.utf8.count < 200 &&
                      part.utf8.allSatisfy { c in
                          (97...122).contains(c) || (65...90).contains(c) || (48...57).contains(c) || [45,46,95].contains(c)
                      }
                  }),
                  names.insert(item.model+"/"+item.path.lowercased()).inserted,
                  (1...2_000_000_000).contains(item.size), (1...2_000_000_000).contains(item.downloadSize),
                  validDigest(item.sha256), validDigest(item.downloadHash),
                  (item.gzipSize == nil) == (item.gzipSHA256 == nil),
                  Self.allows(item.url,redirect:false) else { throw ModelIssue.catalog }
            groups[m,default:[]].append(item)
        }
        for model in SpeechModel.allCases {
            guard let group = groups[model], !group.isEmpty, group.count <= 64 else { throw ModelIssue.catalog }
        }
        records = groups
    }
    static func packaged(in contents:URL) throws -> ModelCatalog {
        let url = contents.appendingPathComponent("Resources/ModelCatalog.json")
        guard let data = try? Data(contentsOf:url) else { throw ModelIssue.catalog }
        return try ModelCatalog(data:data)
    }
    static func allows(_ url:URL?, redirect:Bool) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, url.fragment == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        if host == "raw.githubusercontent.com" || host == "huggingface.co" { return true }
        return redirect && (host.hasSuffix(".hf.co") || host.hasSuffix(".huggingface.co"))
    }
    subscript(_ model:SpeechModel) -> [ModelAsset] { records[model] ?? [] }
    func bytes(_ model:SpeechModel) -> Int64 { self[model].reduce(0) { $0 + $1.downloadSize } }
    func space(_ model:SpeechModel) -> Int64 { self[model].reduce(0) { $0 + $1.size } }
    static func megabytes(_ bytes:Int64) -> String {
        String(Int((Double(bytes)/1_000_000).rounded())) + " МБ"
    }
}

/// Cancellation covers the active HTTP request as well as local verification and extraction.
final class ModelTask: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var active: URLSessionTask?
    var cancelled:Bool { lock.withLock { stopped } }
    func check() throws { if cancelled { throw ModelIssue.cancelled } }
    func register(_ task: URLSessionTask?) throws {
        try lock.withLock {
            if stopped { throw ModelIssue.cancelled }
            active = task
        }
    }
    func cancel() {
        let task = lock.withLock { () -> URLSessionTask? in
            stopped = true
            return active
        }
        task?.cancel()
    }
}

enum ModelFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/io.github.kmckiy.mimo/Models",isDirectory:true)
    static let block = 1 << 20

    /// A model directory must not point at history, another model or an external volume via a link.
    static func checkDirectory(_ url:URL, create:Bool) throws {
        guard url.isFileURL, url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { throw ModelIssue.unsafe }
        if create {
            try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
        }
        var info = stat()
        guard lstat(url.path,&info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              !create || info.st_uid == geteuid() else { throw ModelIssue.unsafe }
    }

    static func file(_ url:URL, write:Bool, append:Bool = false) throws -> FileHandle {
        let flags = (write ? O_WRONLY | O_CREAT | (append ? O_APPEND : 0) : O_RDONLY)
            | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
        let fd = open(url.path,flags,0o600)
        guard fd >= 0 else {
            if errno == ENOSPC { throw ModelIssue.space }
            throw errno == ENOENT ? ModelIssue.notFound : ModelIssue.disk
        }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var s = stat()
        guard fstat(fd,&s) == 0, (s.st_mode & S_IFMT) == S_IFREG,
              !write || (s.st_uid == geteuid() && s.st_nlink == 1) else { throw ModelIssue.unsafe }
        if write && !append { try handle.truncate(atOffset:0) }
        return handle
    }

    static func size(_ url:URL) -> Int64? {
        var info = stat()
        guard lstat(url.path,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    static func verify(_ url:URL, bytes:Int64, digest:String, task:ModelTask) throws {
        try task.check()
        guard size(url) == bytes else { throw ModelIssue.invalid }
        let handle = try file(url,write:false)
        defer { try? handle.close() }
        var hash = SHA256()
        var count:Int64 = 0
        while let data = try handle.read(upToCount:block), !data.isEmpty {
            try task.check()
            count += Int64(data.count)
            guard count <= bytes else { throw ModelIssue.invalid }
            hash.update(data:data)
        }
        let hex = hash.finalize().map { String(format:"%02x",$0) }.joined()
        guard count == bytes, hex == digest else { throw ModelIssue.invalid }
    }
    static func verify(_ directory:URL, assets:[ModelAsset], task:ModelTask = ModelTask()) throws {
        guard !assets.isEmpty else { throw ModelIssue.catalog }
        try checkDirectory(directory,create:false)
        for a in assets {
            try verify(directory.appendingPathComponent(a.path),bytes:a.size,digest:a.sha256,task:task)
        }
    }

    /// The compressed file has already passed its own pinned size and hash.
    static func expand(_ source:URL, to destination:URL, limit:Int64, task:ModelTask) throws {
        let input = try file(source,write:false)
        defer { try? input.close() }
        let fd = dup(input.fileDescriptor)
        guard fd >= 0 else { throw ModelIssue.disk }
        guard let stream = gzdopen(fd,"rb") else { close(fd); throw ModelIssue.invalid }
        defer { gzclose(stream) }
        let output = try file(destination,write:true)
        defer { try? output.close() }
        var buffer = Data(count:block), total:Int64 = 0
        while true {
            try task.check()
            let n = buffer.withUnsafeMutableBytes { p in gzread(stream,p.baseAddress,UInt32(p.count)) }
            guard n >= 0 else { throw ModelIssue.invalid }
            if n == 0 { break }
            total += Int64(n)
            guard total <= limit else { throw ModelIssue.invalid }
            try output.write(contentsOf:buffer.prefix(Int(n)))
        }
        guard total == limit && gzeof(stream) != 0 else { throw ModelIssue.invalid }
    }
}
