import Darwin
import Foundation

/// Deletes through open folders instead of paths. Once a folder is open, swapping it (or any folder above it)
/// for a link cannot send the deletion somewhere else, which leaves no gap after `PathValidator`'s checks.
enum AnchoredRemoval {
    /// Each level takes an open file and some stack, and running out of stack would crash the app: a debug build
    /// does at about 280 levels. Real caches are nowhere near this deep.
    static let maxDepth = 200

    enum Failure: Error, LocalizedError {
        case system(path: String, code: Int32)
        case otherVolume(String)
        case tooDeep(String)

        var errorDescription: String? {
            switch self {
            case .system(let path, let code): "Could not remove \(path): \(String(cString: strerror(code)))"
            case .otherVolume(let path): "Refused because another volume is mounted at this folder: \(path)"
            case .tooDeep(let path): "Could not remove \(path): too many folders inside each other"
            }
        }
    }

    /// Opens `path` for work on entries that are known by name, refusing a link at `anchor` or anywhere below
    /// it. The caller closes the result.
    static func openFolder(_ path: String, below anchor: String) throws -> Int32 {
        let root = open(anchor, O_SEARCH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw openError(errno, path: anchor) }
        defer { close(root) }
        let relative = path.utf8.dropFirst(anchor.utf8.count).drop { $0 == UInt8(ascii: "/") }
        let folder = openat(
            root, relative.isEmpty ? "." : String(decoding: relative, as: UTF8.self),
            O_SEARCH | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        )
        guard folder >= 0 else { throw openError(errno, path: path) }
        return folder
    }

    /// Removes the entry `target` names inside `folder`, its already opened parent. Stops at the first entry that
    /// can't be removed. Links inside the tree are removed themselves and never followed.
    static func remove(_ target: ValidatedTarget, in folder: Int32) throws {
        var parent = stat()
        guard fstat(folder, &parent) == 0 else { throw Failure.system(path: target.path, code: errno) }
        let name = Array((target.path as NSString).lastPathComponent.utf8CString)
        var entry = stat()
        guard fstatat(folder, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw errno == ENOENT
                ? PathValidationError.itemNotFound(target.path)
                : Failure.system(path: target.path, code: errno)
        }
        let type = entry.st_mode & S_IFMT
        guard type == (target.kind == .directory ? S_IFDIR : S_IFREG) else {
            if type == S_IFLNK { throw PathValidationError.symlinkNotAllowed(target.path) }
            throw PathValidationError.unexpectedFileType(
                path: target.path, expected: target.kind, actual: "another type"
            )
        }
        try remove(name, isFolder: type == S_IFDIR, in: folder, path: target.path, device: parent.st_dev, depth: 0)
    }

    private static func remove(
        _ name: [CChar], isFolder: Bool, in parent: Int32, path: @autoclosure () -> String, device: dev_t, depth: Int
    ) throws {
        guard isFolder else {
            // Something else may delete cache files at the same time.
            guard unlinkat(parent, name, 0) != 0 else { return }
            let code = errno
            if code != ENOENT { throw Failure.system(path: path(), code: code) }
            return
        }

        let path = path()
        guard depth < maxDepth else { throw Failure.tooDeep(path) }
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            // An empty folder can be removed without being readable.
            if code == ENOENT || unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT { return }
            // The target itself became a link just now. Deeper down something may be deleted already.
            if depth == 0, code == ELOOP || code == ENOTDIR { throw PathValidationError.symlinkNotAllowed(path) }
            throw Failure.system(path: path, code: code)
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw Failure.system(path: path, code: code)
        }
        defer { closedir(stream) }

        var folder = stat()
        guard fstat(descriptor, &folder) == 0 else { throw Failure.system(path: path, code: errno) }
        guard folder.st_dev == device else { throw Failure.otherVolume(path) }

        // Listed completely first: deleting while reading a folder can skip entries.
        for entry in try entries(of: stream, descriptor: descriptor, path: path) {
            try remove(
                entry.name, isFolder: entry.isFolder, in: descriptor,
                path: POSIXWalk.childPath(path, entry.name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }),
                device: device, depth: depth + 1
            )
        }
        guard unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT else {
            throw Failure.system(path: path, code: errno)
        }
    }

    /// Names are kept as the bytes on disk, so none is changed or lost by a text conversion.
    private static func entries(
        of stream: UnsafeMutablePointer<DIR>, descriptor: Int32, path: String
    ) throws -> [(name: [CChar], isFolder: Bool)] {
        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        var found: [(name: [CChar], isFolder: Bool)] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw Failure.system(path: path, code: errno) }
                return found
            }
            let name = UnsafeRawPointer(entry).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
            if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { continue }
            var isFolder = entry.pointee.d_type == UInt8(DT_DIR)
            if entry.pointee.d_type == UInt8(DT_UNKNOWN) {
                var st = stat()
                isFolder = fstatat(descriptor, name, &st, AT_SYMLINK_NOFOLLOW) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
            }
            found.append((Array(UnsafeBufferPointer(start: name, count: strlen(name) + 1)), isFolder))
        }
    }

    private static func openError(_ code: Int32, path: String) -> any Error {
        switch code {
        case ELOOP, ENOTDIR: PathValidationError.symlinkInParentPath(path)
        case ENOENT: PathValidationError.itemNotFound(path)
        case EACCES, EPERM: PathValidationError.permissionDenied(path)
        default: Failure.system(path: path, code: code)
        }
    }
}
