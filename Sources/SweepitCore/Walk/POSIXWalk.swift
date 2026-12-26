import Darwin

/// Low-level helpers shared by `DirectoryWalker` and `DiskMapScanner`.
enum POSIXWalk {
    /// Device + inode pair identifying a file regardless of how many hard links point at it.
    struct FileIdentity: Hashable, Sendable {
        let device: UInt64
        let inode: UInt64

        init(_ st: stat) {
            device = UInt64(bitPattern: Int64(st.st_dev))
            inode = st.st_ino
        }
    }

    /// Allocated on-disk size (`st_blocks` is in 512-byte units on Darwin).
    /// Never falls back to `st_size`: sparse files and iCloud placeholders really do use 0 blocks.
    static func allocatedBytes(from st: stat) -> Int64 {
        max(0, Int64(st.st_blocks) * 512)
    }

    /// Whether an entry lives on a different volume (mounted disk image, network share) than the walk's root.
    static func isOnOtherVolume(_ st: stat, rootDevice: dev_t) -> Bool {
        st.st_dev != rootDevice
    }

    /// `lstat` that never follows symlinks. Returns the `errno` on failure.
    static func lstatEntry(_ path: String) -> Result<stat, POSIXFailure> {
        var st = stat()
        guard lstat(path, &st) == 0 else { return .failure(POSIXFailure(code: errno)) }
        return .success(st)
    }

    /// Why the folder `path` can't be listed, or `nil` when it can.
    static func openFailure(_ path: String) -> POSIXFailure? {
        guard let dir = opendir(path) else { return POSIXFailure(code: errno) }
        closedir(dir)
        return nil
    }

    /// Whether an entry with this `d_type` can be a folder. Some file systems don't fill the type in, so an
    /// unknown one still has to be looked up. A symlink to a folder is not a folder.
    static func mayBeDirectory(_ type: UInt8) -> Bool {
        type == UInt8(DT_DIR) || type == UInt8(DT_UNKNOWN)
    }

    /// Calls `body` with every entry name of `dirPath` except `.` and `..`.
    /// `directoriesOnly` leaves out entries the listing itself shows are not folders. Callers must still check
    /// the rest with `lstatEntry`.
    /// Returns `nil` on success or the `opendir` failure.
    @discardableResult
    static func forEachEntry(
        in dirPath: String,
        directoriesOnly: Bool = false,
        _ body: (String) throws -> Void
    ) rethrows -> POSIXFailure? {
        guard let dir = opendir(dirPath) else { return POSIXFailure(code: errno) }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            if directoriesOnly && !mayBeDirectory(entry.pointee.d_type) { continue }
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            try body(name)
        }
        return nil
    }

    /// An entry from `forEachStat`. Only valid inside its closure, because the name is not copied.
    struct StatEntry {
        let parent: String
        let nameBytes: UnsafePointer<CChar>
        /// What `lstatEntry` returns for `path`.
        let status: Result<stat, POSIXFailure>

        var name: String { String(cString: nameBytes) }
        var path: String { childPath(parent, name) }
    }

    /// `forEachEntry` plus `lstatEntry` in one step, for walks over many files. The kernel looks each entry up in
    /// the open folder instead of resolving its full path again, and names and paths are only built when read.
    /// `directoriesOnly` works as in `forEachEntry` and saves the lookup of every entry it leaves out.
    @discardableResult
    static func forEachStat(
        in dirPath: String,
        directoriesOnly: Bool = false,
        _ body: (StatEntry) throws -> Void
    ) rethrows -> POSIXFailure? {
        guard let dir = opendir(dirPath) else { return POSIXFailure(code: errno) }
        defer { closedir(dir) }
        let descriptor = dirfd(dir)
        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        while let entry = readdir(dir) {
            if directoriesOnly && !mayBeDirectory(entry.pointee.d_type) { continue }
            let name = UnsafeRawPointer(entry).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
            if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { continue }
            var st = stat()
            let status: Result<stat, POSIXFailure> = fstatat(descriptor, name, &st, AT_SYMLINK_NOFOLLOW) == 0
                ? .success(st)
                : .failure(POSIXFailure(code: errno))
            try body(StatEntry(parent: dirPath, nameBytes: name, status: status))
        }
        return nil
    }

    /// Fills the buffer with the next entries of an open folder. Returns how many, 0 at the end, or -1 on failure.
    typealias BulkRead = (_ folder: Int32, _ buffer: UnsafeMutableRawBufferPointer) -> Int

    /// Same entries as `forEachStat`, with far fewer system calls: `getattrlistbulk` returns many files at once.
    /// Only for showing sizes. Anything that decides about a removal uses `forEachStat`.
    ///
    /// Only regular files with a size on disk use the bulk data, and of their mode only the file type is filled in.
    /// Everything else is looked up as in `forEachStat`: for a mount point, bulk data describes the folder
    /// underneath, not the volume.
    /// When a bulk read fails or makes no sense, `forEachStat` reads the folder and `body` gets the entries it
    /// has not seen yet.
    @discardableResult
    static func forEachStatInBulk(
        in dirPath: String,
        read: BulkRead = readBulk,
        _ body: (StatEntry) throws -> Void
    ) rethrows -> POSIXFailure? {
        // Opening a folder that exists only in the cloud would download its listing and wait. With this off it fails.
        // Never do this in `forEachStat` or for the process: the idle check ignores folders it can't list, so an
        // active project would look idle and its build folders would be offered for cleaning.
        let cloudFetch = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let oldPolicy = getiopolicy_np(cloudFetch, IOPOL_SCOPE_THREAD)
        if oldPolicy >= 0 { setiopolicy_np(cloudFetch, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) }
        defer { if oldPolicy >= 0 { setiopolicy_np(cloudFetch, IOPOL_SCOPE_THREAD, oldPolicy) } }

        let folder = open(dirPath, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
        guard folder >= 0 else { return POSIXFailure(code: errno) }
        defer { close(folder) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 32_768, alignment: 8)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0)

        /// Names already passed to `body`, each followed by a zero.
        var seen: [CChar] = []
        reading: while true {
            let count = read(folder, buffer)
            if count == 0 { return nil }
            if count < 0 { break }
            var rest = UnsafeRawBufferPointer(buffer)
            for _ in 0..<count {
                guard let entry = BulkEntry(at: rest) else { break reading }
                rest = UnsafeRawBufferPointer(rebasing: rest[entry.length...])
                if strcmp(entry.name, ".") == 0 || strcmp(entry.name, "..") == 0 { continue }
                seen.append(contentsOf: UnsafeBufferPointer(start: entry.name, count: strlen(entry.name) + 1))

                var st = stat()
                let status: Result<stat, POSIXFailure> = if let file = entry.regularFile {
                    .success(file)
                } else if fstatat(folder, entry.name, &st, AT_SYMLINK_NOFOLLOW) == 0 {
                    .success(st)
                } else {
                    .failure(POSIXFailure(code: errno))
                }
                try body(StatEntry(parent: dirPath, nameBytes: entry.name, status: status))
            }
        }

        let seenNames = Set(seen.split(separator: 0))
        return try forEachStat(in: dirPath) { entry in
            let name = UnsafeBufferPointer(start: entry.nameBytes, count: strlen(entry.nameBytes))
            if seenNames.isEmpty || !seenNames.contains(ArraySlice(name)) { try body(entry) }
        }
    }

    static func readBulk(_ folder: Int32, into buffer: UnsafeMutableRawBufferPointer) -> Int {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        // Asking for the access rules (ACL) makes a file that has any come back with an error or an extra attribute,
        // so it is looked up as in `forEachStat`. Otherwise bulk data shows sizes that its rules hide from a lookup.
        wanted.commonattr = BulkEntry.commonAttributes | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_EXTENDED_SECURITY)
        wanted.fileattr = BulkEntry.fileAttributes
        return Int(getattrlistbulk(folder, &wanted, buffer.baseAddress, buffer.count, 0))
    }

    static func childPath(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/\(name)" : "\(parent)/\(name)"
    }
}

struct POSIXFailure: Error {
    let code: Int32

    var isPermissionDenied: Bool { code == EACCES || code == EPERM }
}

/// One entry in the buffer of `getattrlistbulk`. `nil` when the data makes no sense.
/// Only valid while the buffer is, because the name is not copied.
private struct BulkEntry {
    static let commonAttributes = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
        | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
        | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FILEID)
    static let fileAttributes = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)

    let length: Int
    let name: UnsafePointer<CChar>
    /// Set only for a regular file with every attribute present and a size on disk.
    let regularFile: stat?

    /// The kernel packs an entry as its length, the set of attributes it returned, and then those attributes in a
    /// fixed order. The name is a reference to text further on.
    init?(at buffer: UnsafeRawBufferPointer) {
        var lengthField = BulkFields(bytes: buffer)
        guard let length = lengthField.next(UInt32.self).map(Int.init),
              length > 0, length <= buffer.count
        else { return nil }
        let bytes = UnsafeRawBufferPointer(rebasing: buffer[..<length])
        var fields = BulkFields(bytes: bytes, offset: lengthField.offset)

        guard let returned = fields.next(attribute_set_t.self) else { return nil }
        var error: UInt32 = 0
        if returned.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0 {
            guard let value = fields.next(UInt32.self) else { return nil }
            error = value
        }
        let nameField = fields.offset
        guard returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0,
              let reference = fields.next(attrreference_t.self)
        else { return nil }
        let nameStart = nameField + Int(reference.attr_dataoffset)
        let nameEnd = nameStart + Int(reference.attr_length)
        guard nameStart >= fields.offset, nameStart < nameEnd, nameEnd <= length,
              bytes[nameStart] != 0, bytes[nameStart..<nameEnd].contains(0),
              let base = bytes.baseAddress
        else { return nil }

        self.length = length
        name = base.advanced(by: nameStart).assumingMemoryBound(to: CChar.self)
        let isComplete = error == 0
            && returned.commonattr & ~attrgroup_t(ATTR_CMN_ERROR) == Self.commonAttributes
            && returned.fileattr == Self.fileAttributes
        regularFile = isComplete ? Self.regularFile(from: &fields) : nil
    }

    private static func regularFile(from fields: inout BulkFields) -> stat? {
        guard let device = fields.next(dev_t.self),
              let type = fields.next(fsobj_type_t.self), type == VREG.rawValue,
              let modified = fields.next(timespec.self),
              let inode = fields.next(UInt64.self),
              let links = fields.next(UInt32.self),
              // For a few compressed files bulk data says 0 bytes where a lookup says 4 KB, so 0 is looked up.
              let allocated = fields.next(off_t.self), allocated > 0
        else { return nil }
        var st = stat()
        st.st_mode = S_IFREG
        st.st_dev = device
        st.st_ino = inode
        st.st_nlink = nlink_t(clamping: links)
        st.st_blocks = allocated / 512 + (allocated % 512 > 0 ? 1 : 0)
        st.st_mtimespec = modified
        return st
    }
}

/// Reads packed values one after another. Returns `nil` instead of reading past the end.
private struct BulkFields {
    let bytes: UnsafeRawBufferPointer
    var offset = 0

    mutating func next<T: BitwiseCopyable>(_: T.Type) -> T? {
        guard MemoryLayout<T>.size <= bytes.count - offset else { return nil }
        defer { offset += MemoryLayout<T>.size }
        return bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
    }
}
