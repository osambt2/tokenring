import Foundation

/// Reads newline-delimited JSON files incrementally.
public enum JSONLines {
    private static let newline = UInt8(ascii: "\n")

    /// Bytes read per chunk. Large logs (100 MB+) are streamed, never loaded whole.
    public static let chunkSize = 4 * 1024 * 1024

    /// Calls `body` for every *complete* line from `offset` onward.
    ///
    /// Returns the offset just past the last complete line. A trailing line
    /// without a newline is still being written; it is not consumed, so the
    /// next call picks it up once it is finished. If the file is now shorter
    /// than `offset` (it was truncated or replaced), reading restarts at 0.
    @discardableResult
    public static func forEachLine(
        in url: URL,
        from offset: UInt64 = 0,
        chunkSize: Int = JSONLines.chunkSize,
        _ body: (Data) throws -> Void
    ) throws -> UInt64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let size = try handle.seekToEnd()
        var start = offset
        if start > size { start = 0 }
        try handle.seek(toOffset: start)

        var consumed = start
        var carry = Data()
        while true {
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: chunkSize) }
            guard let chunk, !chunk.isEmpty else { break }

            var buffer = carry
            buffer.append(chunk)
            var lineStart = buffer.startIndex
            while let newlineIndex = buffer[lineStart...].firstIndex(of: newline) {
                if newlineIndex > lineStart {
                    try autoreleasepool { try body(buffer[lineStart..<newlineIndex]) }
                }
                lineStart = buffer.index(after: newlineIndex)
            }
            consumed += UInt64(buffer.distance(from: buffer.startIndex, to: lineStart))
            carry = Data(buffer[lineStart...])
        }
        return consumed
    }

    /// All `.jsonl` files under `root`, recursively. A missing root yields nothing.
    public static func files(under root: URL) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                result.append(url)
            }
        }
        return result.sorted { $0.path < $1.path }
    }
}

extension Data {
    /// Cheap byte search, used to skip lines before paying for JSON decoding.
    func containsBytes(_ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, count >= needle.count else { return false }
        return withUnsafeBytes { raw -> Bool in
            let hay = raw.bindMemory(to: UInt8.self)
            let first = needle[0]
            let last = hay.count - needle.count
            var i = 0
            while i <= last {
                if hay[i] == first {
                    var j = 1
                    while j < needle.count && hay[i + j] == needle[j] { j += 1 }
                    if j == needle.count { return true }
                }
                i += 1
            }
            return false
        }
    }
}

enum ISODate {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        if let date = try? fractional.parse(string) { return date }
        if let date = try? plain.parse(string) { return date }
        return nil
    }
}
