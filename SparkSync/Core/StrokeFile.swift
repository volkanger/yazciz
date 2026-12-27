// Decodes the pen data a Bamboo Spark sends for one page.
// Format knowledge comes from the Tuhi project (GPL-2.0-or-later):
// https://github.com/tuhiproject/tuhi
import Foundation

struct InkPoint: Equatable, Sendable {
    var x: Int   // 10 µm units
    var y: Int
    var pressure: Int
}

struct StrokeFile: Sendable {
    enum ParseError: Error { case unknownFormat }

    private(set) var strokes: [[InkPoint]] = []
    /// False when decoding stopped before the end of the data.
    private(set) var isComplete = true

    init(_ data: [UInt8]) throws {
        var offset = 0
        var files = 0
        while let size = Self.headerSize(data, at: offset) {
            files += 1
            offset += size
            let ok = decodeStrokes(data, &offset)
            if !ok { isComplete = false; break }
        }
        if files == 0 { throw ParseError.unknownFormat }
    }

    private static func headerSize(_ d: [UInt8], at i: Int) -> Int? {
        guard i + 4 <= d.count else { return nil }
        switch Array(d[i..<i + 4]) {
        case [0x62, 0x38, 0x62, 0x74]: return 4                              // Spark, Slate
        case [0x67, 0x82, 0x69, 0x65]: return i + 16 <= d.count ? 16 : nil   // Intuos Pro Paper
        default: return nil
        }
    }

    /// Returns false if the data was malformed or truncated. Points decoded so far are kept.
    private mutating func decodeStrokes(_ d: [UInt8], _ i: inout Int) -> Bool {
        var current: [InkPoint] = []
        var last = InkPoint(x: 0, y: 0, pressure: 0)
        var delta = InkPoint(x: 0, y: 0, pressure: 0)

        func flush(_ strokes: inout [[InkPoint]]) {
            if !current.isEmpty { strokes.append(current); current = [] }
        }
        defer { flush(&strokes) }

        while i < d.count {
            // Each packet is one mask byte, then one payload byte per set bit.
            let header = d[i]
            let size = 1 + header.nonzeroBitCount
            guard i + size <= d.count else { return false }
            let payload = Array(d[(i + 1)..<(i + size)])
            let allFF = payload.allSatisfy { $0 == 0xff }

            if header == 0xfc && allFF {                       // end of stroke
                flush(&strokes)
            } else if header == 0xff && allFF {                // end of file
                i += size
                return true
            } else if header & 0x3 == 0 {
                guard Self.apply(header, payload[...], &last, &delta) else { return false }
                current.append(last)
            } else if payload.first == 0xfa || payload.starts(with: [0xff, 0xee, 0xee]) {
                flush(&strokes)
                delta = InkPoint(x: 0, y: 0, pressure: 0)
                if payload[0] == 0xfa, payload.count > 1, payload[1] & 0x80 != 0 {
                    i += size + 9                              // a pen ID packet follows
                    if i > d.count { return false }
                    continue
                }
            } else if payload.starts(with: [0xff, 0xff]) {     // point, same layout as a delta
                guard Self.apply(header & ~0x3, payload.dropFirst(2), &last, &delta) else { return false }
                current.append(last)
            }
            // Lost-point markers and unknown packets are skipped.
            i += size
        }
        return true
    }

    /// Two mask bits per axis: 0 = no data, 2 = signed 8-bit delta, 3 = absolute 16-bit value.
    /// Deltas accumulate from one point to the next until an absolute value resets them.
    private static func apply(_ mask: UInt8, _ payload: ArraySlice<UInt8>,
                              _ last: inout InkPoint, _ delta: inout InkPoint) -> Bool {
        var bytes = payload
        let axes: [(UInt8, WritableKeyPath<InkPoint, Int>)] = [(2, \.x), (4, \.y), (6, \.pressure)]
        for (shift, axis) in axes {
            switch (mask >> shift) & 0x3 {
            case 0:
                break
            case 2:
                guard let b = bytes.popFirst() else { return false }
                delta[keyPath: axis] += Int(Int8(bitPattern: b))
            case 3:
                guard let lo = bytes.popFirst(), let hi = bytes.popFirst() else { return false }
                last[keyPath: axis] = Int(lo) | Int(hi) << 8
                delta[keyPath: axis] = 0
            default:
                return false
            }
            last[keyPath: axis] += delta[keyPath: axis]
        }
        return true
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
    }
    static func checksum(_ data: [UInt8]) -> UInt32 {
        ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
    }
}
