import Darwin
import Foundation

// Swift encodes a String-backed enum as its raw string, never its display name.
extension SpeechModel: Codable {}

/// Owned by the menu controller. The newest successful transcription is first.
final class DictationHistory {
    struct Entry: Codable, Equatable {
        let id: UUID
        let text: String
        let date: Date
        let model: SpeechModel
    }

    private(set) var entries: [Entry] = []
    private(set) var hasLoadError = false
    private let directory: URL
    private let filename = "history.json"
    private let maxBytes = 4 * 1024 * 1024
    private let limit = 50
    private enum Failure: Error { case unavailable, damaged }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.kmckiy.mimo", isDirectory: true)
        do {
            guard let dir = try openDirectory(create: false) else { return }
            defer { close(dir) }
            entries = try readEntries(dir)
        } catch { hasLoadError = true }
    }

    private func valid(_ text: String) -> Bool {
        text.utf8.count <= 64 * 1024 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    func add(_ text: String, model: SpeechModel) -> Bool {
        guard valid(text) else { return false }
        return update { list in
            list.insert(Entry(id: UUID(), text: text, date: Date(), model: model), at: 0)
            if list.count > limit { list.removeLast() }
            return true
        }
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool {
        update { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            list.remove(at: index)
            return true
        }
    }

    /// An explicit clear can also discard a damaged regular file.
    @discardableResult
    func clear() -> Bool {
        do {
            if let dir = try openDirectory(create: false) {
                defer { close(dir) }
                try writeEntries([], in: dir)
            }
            entries = []
            hasLoadError = false
            return true
        } catch { return false }
    }

    private func update(_ change: (inout [Entry]) -> Bool) -> Bool {
        guard !hasLoadError else { return false }
        do {
            guard let dir = try openDirectory(create: true) else { return false }
            defer { close(dir) }
            // Revalidate the on-disk contents before replacing them. A broken
            // or externally modified file must not be overwritten from a stale menu.
            var list: [Entry]
            do { list = try readEntries(dir) }
            catch { hasLoadError = true; return false }
            guard change(&list) else { return false }
            try writeEntries(list, in: dir)
            entries = list
            return true
        } catch { return false }
    }

    // Pin the parent and the private directory before any relative file operation.
    private func openDirectory(create: Bool) throws -> Int32? {
        let name = directory.lastPathComponent
        guard directory.isFileURL, !directory.path.utf8.contains(0),
              !["", "/", ".", ".."].contains(name) else { throw Failure.unavailable }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
        let parent = open(directory.deletingLastPathComponent().path, flags)
        if parent < 0 && errno == ENOENT && !create { return nil }
        guard parent >= 0 else { throw Failure.unavailable }
        defer { close(parent) }
        if create && mkdirat(parent, name, 0o700) != 0 && errno != EEXIST { throw Failure.unavailable }
        let dir = openat(parent, name, flags)
        if dir < 0 && errno == ENOENT && !create { return nil }
        guard dir >= 0 else { throw Failure.unavailable }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == 0o700 || fchmod(dir, 0o700) == 0 else {
            close(dir)
            throw Failure.unavailable
        }
        return dir
    }

    private func metadata(_ dir: Int32) throws -> stat? {
        var info = stat()
        if fstatat(dir, filename, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw Failure.unavailable
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1 else { throw Failure.unavailable }
        return info
    }

    private func readEntries(_ dir: Int32) throws -> [Entry] {
        guard let info = try metadata(dir) else { return [] }
        guard info.st_size > 0, info.st_size <= maxBytes else { throw Failure.damaged }
        let fd = openat(dir, filename, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
              opened.st_nlink == 1, opened.st_mode & 0o7777 == 0o600 || fchmod(fd, 0o600) == 0,
              let data = try file.read(upToCount: Int(info.st_size) + 1),
              data.count == info.st_size else { throw Failure.unavailable }
        let list = try JSONDecoder().decode([Entry].self, from: data)
        guard list.count <= limit, Set(list.map(\.id)).count == list.count,
              list.allSatisfy({ valid($0.text) && $0.date.timeIntervalSinceReferenceDate.isFinite })
        else { throw Failure.damaged }
        return list
    }

    private func writeEntries(_ list: [Entry], in dir: Int32) throws {
        if list.isEmpty {
            if try metadata(dir) != nil && unlinkat(dir, filename, 0) != 0 { throw Failure.unavailable }
            return
        }
        let data = try JSONEncoder().encode(list)
        guard data.count <= maxBytes else { throw Failure.unavailable }
        let temp = ".history-" + UUID().uuidString
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); unlinkat(dir, temp, 0) }
        guard fchmod(fd, 0o600) == 0 else { throw Failure.unavailable }
        try file.write(contentsOf: data)
        try file.synchronize()
        _ = try metadata(dir)
        guard renameat(dir, temp, dir, filename) == 0 else { throw Failure.unavailable }
    }
}
