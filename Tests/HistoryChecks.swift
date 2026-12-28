import Foundation

enum HistoryChecks {
    static func temporaryDirectory() -> URL {
        // Foundation can shorten /private/tmp to the /tmp symlink. Resolve
        // only the system test root, before creating our isolated fixture.
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            fatalError("Cannot create isolated history fixture")
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("mimo-history-tests-" + UUID().uuidString, isDirectory: true)
    }

    static func run(_ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        let root = temporaryDirectory()
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("fixture", isDirectory: true)
        let file = folder.appendingPathComponent("history.json")
        func fixture() -> DictationHistory { DictationHistory(directory: folder) }
        func permissions(_ url: URL) throws -> Int? {
            try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }

        let store = fixture()
        check(!store.hasLoadError && store.entries.isEmpty, "no history before first use")
        check(store.clear() && !fm.fileExists(atPath: folder.path), "missing history needs no files")
        check(!store.add(" \n\t ", model: .tiny), "ignore empty dictation")
        check(!store.add(String(repeating: "x", count: 65537), model: .tiny), "reject oversized phrase")
        let phrase = "Проверка теста.\nOne, two. 🎙️"
        check(store.add(phrase, model: .whisper), "store multiline Unicode")
        check(try permissions(folder) == 0o700, "private history directory")
        check(try permissions(file) == 0o600, "private history file")
        let bytes = try Data(contentsOf: file)
        let json = try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]]
        let keys = json?.first?.keys.map { $0 }.sorted()
        check(keys == ["date", "id", "model", "text"] && json?.first?["model"] as? String == "whisper",
              "only the transcript, id, date and model raw value")
        check(fixture().entries == store.entries && store.entries.first?.text == phrase, "history survives relaunch")
        let previous = try FileHandle(forReadingFrom: file)
        defer { try? previous.close() }
        check(store.add("second", model: .parakeet), "append second phrase")
        check(try previous.readToEnd() == bytes, "atomic replacement leaves original inode intact")
        check(store.entries.map(\.model) == [.parakeet, .whisper], "newest first")
        check(!store.remove(UUID()), "unknown entry cannot remove a different one")
        let older = store.entries[1].id
        check(store.remove(older) && fixture().entries == store.entries && store.entries.count == 1,
              "delete a single phrase by UUID")
        check(store.remove(store.entries[0].id) && !fm.fileExists(atPath: file.path), "last removal deletes the JSON")
        for i in 0..<53 {
            guard store.add("sample-\(i)", model: .tiny) else {
                check(false, "history retention fixture")
                return
            }
        }
        let disk = fixture().entries
        check(disk.count == 50 && disk.first?.text == "sample-52" && disk.last?.text == "sample-3",
              "retain the latest fifty phrases")
        check(try fm.contentsOfDirectory(atPath: folder.path) == ["history.json"], "no residual staging files")
        check(store.clear() && store.entries.isEmpty && !fm.fileExists(atPath: file.path), "clear removes history")

        let damaged = Data("{invalid".utf8)
        try damaged.write(to: file)
        let broken = fixture()
        check(broken.hasLoadError && !broken.add("test", model: .tiny), "refuse to overwrite corrupt history")
        check(!store.add("test", model: .tiny) && store.hasLoadError, "detect corruption after launch")
        check(try Data(contentsOf: file) == damaged, "preserve damaged bytes")
        check(broken.clear() && !broken.hasLoadError && broken.add("test", model: .tiny),
              "explicit clear recovers damaged history")
        let tooLarge = Data(repeating: 32, count: 4 * 1024 * 1024 + 1)
        try tooLarge.write(to: file)
        let oversized = fixture()
        check(oversized.hasLoadError && !oversized.add("test", model: .tiny), "limit history file size")
        check(oversized.clear(), "explicitly remove oversized history")

        let outside = root.appendingPathComponent("outside.json")
        try bytes.write(to: outside)
        try fm.createSymbolicLink(at: file, withDestinationURL: outside)
        let linked = fixture()
        check(linked.hasLoadError && linked.entries.isEmpty && !linked.clear(),
              "reject a symlink at history.json")
        check(!broken.add("test", model: .tiny), "reject link swapped in after loading")
        try fm.removeItem(at: file)
        try fm.linkItem(at: outside, to: file)
        let hardLink = fixture()
        check(hardLink.hasLoadError && !hardLink.clear(), "reject a hard-linked file")
        try fm.removeItem(at: file)
        let alias = root.appendingPathComponent("linked-folder", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        for url in [alias, alias.appendingPathComponent("nested", isDirectory: true)] {
            let other = DictationHistory(directory: url)
            check(other.hasLoadError && !other.add("test", model: .tiny) && !other.clear(),
                  "reject links in the history directory path")
        }
        check(try Data(contentsOf: outside) == bytes, "link targets remain untouched")
    }
}
