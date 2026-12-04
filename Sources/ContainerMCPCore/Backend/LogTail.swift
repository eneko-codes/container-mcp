import Foundation

/// A log the server reads from its end, in pieces, so that a page never loads the whole log.
public protocol LogSource: Sendable {
    /// The length of the log in bytes.
    var size: Int { get }
    /// At most `count` bytes starting `offset` bytes into the log.
    func read(from offset: Int, count: Int) throws -> Data
}

/// Turns the end of a log into rows a page can be cut from.
///
/// A log is read newest first, because that is the end an operator wants and the end that
/// stays put as the log grows: row 1 is the last line, and `offset` counts rows back from it.
/// A line longer than the row width is split into rows of at most that many characters
/// (Unicode scalars, counted by their first byte), so that every character of a very long
/// line can be reached.
public enum LogTail {

    /// The most that is read from the end of a log, so that a very large one cannot fill
    /// the server's memory. Older output cannot be reached.
    public static let readBytes = 20_971_520

    /// How much one read takes.
    static let chunkBytes = 65_536

    /// The rows of the last `readBytes` of `source` up to the `needed` newest, newest first,
    /// with how many rows those bytes hold in all and whether they start at the beginning
    /// of the log. Counting reads every byte but keeps none; the rows come from reading back
    /// from the end only until `needed` rows are whole.
    public static func newestRows(
        of source: any LogSource, needed: Int, width: Int, readBytes: Int = LogTail.readBytes
    ) throws -> (rows: [String], total: Int, startsAtBeginning: Bool) {
        let windowStart = max(source.size - readBytes, 0)
        let startsAtBeginning = windowStart == 0

        var total = RowCounter(width: width)
        var end = source.size
        while end > windowStart {
            let start = max(end - chunkBytes, windowStart)
            total.consume(try source.read(from: start, count: end - start))
            end = start
        }

        var tail = RowCounter(width: width)
        var pieces: [Data] = []
        end = source.size
        while end > windowStart, tail.rows < needed {
            let start = max(end - chunkBytes, windowStart)
            let chunk = try source.read(from: start, count: end - start)
            tail.consume(chunk)
            pieces.append(chunk)
            end = start
        }
        let reachedStart = end == windowStart
        let data = pieces.reversed().reduce(into: Data()) { $0.append($1) }
        return (
            rows(data, startsAtBeginning: reachedStart && startsAtBeginning, width: width),
            total.finish(startsAtBeginning: startsAtBeginning), startsAtBeginning
        )
    }

    /// The rows of `data`, newest first. `startsAtBeginning` says whether `data` starts at a
    /// line's start; when it does not, its first line is a fragment and is dropped. The pieces
    /// of one long line come out newest first too, so in reverse order.
    public static func rows(_ data: Data, startsAtBeginning: Bool, width: Int) -> [String] {
        let bytes = [UInt8](data)
        var lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        if !startsAtBeginning, !lines.isEmpty { lines.removeFirst() }
        var rows: [String] = []
        rows.reserveCapacity(lines.count)
        for line in lines.reversed() {
            var pieces: [String] = []
            var pieceStart = line.startIndex
            var scalars = 0
            for index in line.indices where isLeadByte(line[index]) {
                if scalars == width {
                    pieces.append(String(decoding: line[pieceStart..<index], as: UTF8.self))
                    pieceStart = index
                    scalars = 0
                }
                scalars += 1
            }
            pieces.append(String(decoding: line[pieceStart...], as: UTF8.self))
            rows.append(contentsOf: pieces.reversed())
        }
        return rows
    }

    /// The page that starts `offset` rows in: at most `limit` rows, and stopping earlier when
    /// the next row would take the page past `maximumBytes` of text (a newline counted after
    /// each row). A page always holds one row when there is one, so that a page can always
    /// be followed by the next. Newest first, as `rows` has them.
    public static func page(of rows: [String], offset: Int, limit: Int, maximumBytes: Int) -> [String] {
        var page: [String] = []
        var bytes = 0
        for row in rows.dropFirst(offset).prefix(limit) {
            let cost = row.utf8.count + 1
            if !page.isEmpty, bytes + cost > maximumBytes { break }
            bytes += cost
            page.append(row)
        }
        return page
    }

    /// Every byte that starts a Unicode scalar; continuation bytes are 10xxxxxx.
    static func isLeadByte(_ byte: UInt8) -> Bool {
        byte & 0xC0 != 0x80
    }

    /// Counts the rows `rows` would make of a log fed to it from its end, chunk by chunk,
    /// without keeping the bytes.
    struct RowCounter {
        let width: Int
        /// Rows of the lines that are whole so far.
        private(set) var rows = 0
        /// The line being read, from its end: its scalars and whether it has any byte.
        private var scalars = 0
        private var hasBytes = false
        /// Whether that line is the last one of the log, which ends in a newline or not.
        private var atEnd = true

        init(width: Int) {
            self.width = width
        }

        private func rows(of scalars: Int) -> Int {
            max(1, (scalars + width - 1) / width)
        }

        /// `chunk` is the part of the log just before every byte consumed so far.
        mutating func consume(_ chunk: Data) {
            for byte in chunk.reversed() {
                if byte == 0x0A {
                    // What follows the log's last newline is a line only when it holds a byte.
                    if !(atEnd && !hasBytes) { rows += rows(of: scalars) }
                    atEnd = false
                    scalars = 0
                    hasBytes = false
                } else {
                    hasBytes = true
                    if isLeadByte(byte) { scalars += 1 }
                }
            }
        }

        /// All rows, once every byte has been consumed. The first line counts only when the
        /// bytes start at the beginning of the log; otherwise it is a fragment.
        func finish(startsAtBeginning: Bool) -> Int {
            guard startsAtBeginning, !(atEnd && !hasBytes) else { return rows }
            return rows + rows(of: scalars)
        }
    }
}
