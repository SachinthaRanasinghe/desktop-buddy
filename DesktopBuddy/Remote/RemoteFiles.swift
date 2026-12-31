import Foundation

/// The files an iPhone may see: the same places Bimo may touch (home folder, no credentials, no app data),
/// without hidden items. Read only.
nonisolated enum RemoteFiles {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static let off = "Opening files is turned off on the Mac. Turn it on in Bimo's Settings, iPhone."
    static let limit = 1_000
    static let partSize = 262_144

    /// Folders to start from.
    static func places(_ paths: PathPolicy, workspace: URL) -> RemoteFolder {
        let folders = ["Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"].map { paths.home.appendingPathComponent($0) }
        // Not opened here: macOS may ask for access to a folder the first time, which should happen only when it is wanted.
        let items = ([(workspace, "Made by Bimo")] + folders.map { ($0, $0.lastPathComponent) }).filter { isFolder($0.0) }
        return RemoteFolder(name: "Files", place: "~", items: items.map { RemoteFile(path: $0.0.path, name: $0.1, isFolder: true, size: 0, modified: .distantPast) })
    }

    static func list(_ path: String, _ paths: PathPolicy) throws -> RemoteFolder {
        let url = try allowed(path, paths)
        guard isFolder(url) else { throw Problem("This folder is not on the Mac any more.") }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        let found: [URL]
        do {
            found = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        } catch {
            throw Problem("The Mac could not open this folder. macOS may be asking there whether Bimo may use it.")
        }
        let items = found.compactMap { item -> RemoteFile? in
            guard paths.isAllowed(item), let values = try? item.resourceValues(forKeys: Set(keys)), values.isPackage != true else { return nil }
            return RemoteFile(path: item.path, name: item.lastPathComponent, isFolder: isFolder(item), size: Int64(values.fileSize ?? 0),
                              modified: values.contentModificationDate ?? .distantPast)
        }.sorted { $0.modified > $1.modified }
        return RemoteFolder(name: url.lastPathComponent, place: paths.display(url), items: Array(items.prefix(limit)), more: max(0, items.count - limit))
    }

    /// Links are followed first, so one that leads somewhere forbidden is refused.
    private static func allowed(_ path: String, _ paths: PathPolicy) throws -> URL {
        guard path.hasPrefix("/") else { throw Problem("This is not a full path.") }
        let url: URL
        do { url = try paths.resolve(path) } catch { throw Problem(error.localizedDescription) }
        let parts = url.path.dropFirst(paths.home.path.count).split(separator: "/")
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { throw Problem("Hidden files are not sent.") }
        return url
    }

    static func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }

    /// Nil when the file is gone or may not be sent.
    static func size(_ url: URL, _ paths: PathPolicy) -> Int64? {
        guard let url = try? allowed(url.path, paths), let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return nil }
        return Int64(values.fileSize ?? 0)
    }

    /// Reads one file in parts. Used by one task at a time.
    final class Reader: @unchecked Sendable {
        let url: URL
        let info: RemoteFileInfo
        private let handle: FileHandle
        private var left: Int64

        init(_ fetch: RemoteFetch, _ paths: PathPolicy) throws {
            url = try allowed(fetch.path, paths)
            // Checked on the open file, so it cannot be swapped in between. Pipes and devices would never end.
            let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw Problem(errno == ENOENT ? "This file is not on the Mac any more." : "The Mac could not open this file.") }
            handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var status = stat()
            guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw Problem("Only files can be sent, not folders.") }
            let size = Int64(status.st_size), stamp = "\(size)-\(status.st_mtimespec.tv_sec)-\(status.st_mtimespec.tv_nsec)-\(status.st_ino)"
            let offset = fetch.stamp == stamp && (0...size).contains(fetch.offset) ? fetch.offset : 0
            info = RemoteFileInfo(name: url.lastPathComponent, size: size, stamp: stamp, offset: offset)
            left = size - offset
            try handle.seek(toOffset: UInt64(offset))
        }

        /// The next part, or nil at the end.
        func next() throws -> Data? {
            guard left > 0 else { return nil }
            guard let data = try handle.read(upToCount: Int(min(left, Int64(partSize)))), !data.isEmpty else { throw Problem("The file changed on the Mac while it was sent. Try again.") }
            left -= Int64(data.count)
            return data
        }
    }
}
