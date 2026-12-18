import Foundation

public protocol LogSource: Sendable {
    var size: Int { get }
    func read(from offset: Int, count: Int) throws -> Data
}

public enum LogTail {
    public static let readBytes = 20_971_520

    static let chunkBytes = 65_536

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

    static func isLeadByte(_ byte: UInt8) -> Bool {
        byte & 0xC0 != 0x80
    }

    struct RowCounter {
        let width: Int
        private(set) var rows = 0
        private var scalars = 0
        private var hasBytes = false
        private var atEnd = true

        init(width: Int) {
            self.width = width
        }

        private func rows(of scalars: Int) -> Int {
            max(1, (scalars + width - 1) / width)
        }

        mutating func consume(_ chunk: Data) {
            for byte in chunk.reversed() {
                if byte == 0x0A {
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

        func finish(startsAtBeginning: Bool) -> Int {
            guard startsAtBeginning, !(atEnd && !hasBytes) else { return rows }
            return rows + rows(of: scalars)
        }
    }
}
