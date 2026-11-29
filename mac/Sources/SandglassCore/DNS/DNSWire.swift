import Foundation

/// The low-level reading and writing of DNS wire format (RFC 1035 §4), shared by queries and
/// responses.
///
/// Everything here reads packets that arrive from the network, from any process on the Mac or
/// from an upstream that may be hostile, so every read is bounds-checked and returns `nil`
/// instead of trapping. Nothing here loops without a bound.
enum DNSWire {
    /// RFC 1035 §2.3.4: a name is at most 255 bytes on the wire, length bytes included.
    static let maxNameLength = 255
    /// More hops than any honest packet needs. The strictly-decreasing rule in `readName`
    /// already rules out loops; this caps the work a crafted chain of pointers can cause.
    static let maxPointerHops = 64
    static let headerLength = 12
    static let dot = UInt8(ascii: ".")

    static func u16(_ bytes: [UInt8], _ index: Int) -> UInt16? {
        guard index >= 0, index + 2 <= bytes.count else { return nil }
        return UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
    }

    static func u32(_ bytes: [UInt8], _ index: Int) -> UInt32? {
        guard index >= 0, index + 4 <= bytes.count else { return nil }
        return UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16
            | UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
    }

    static func set16(_ value: UInt16, in bytes: inout [UInt8], at index: Int) {
        guard index >= 0, index + 2 <= bytes.count else { return }
        bytes[index] = UInt8(value >> 8)
        bytes[index + 1] = UInt8(value & 0xFF)
    }

    static func set32(_ value: UInt32, in bytes: inout [UInt8], at index: Int) {
        guard index >= 0, index + 4 <= bytes.count else { return }
        for shift in 0..<4 { bytes[index + shift] = UInt8((value >> (24 - 8 * UInt32(shift))) & 0xFF) }
    }

    static func append16(_ value: UInt16, to bytes: inout [UInt8]) {
        bytes.append(UInt8(value >> 8))
        bytes.append(UInt8(value & 0xFF))
    }

    static func append32(_ value: UInt32, to bytes: inout [UInt8]) {
        for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((value >> UInt32(shift)) & 0xFF)) }
    }

    /// Reads a possibly compressed name starting at `start`.
    ///
    /// Returns the labels in their original case and the offset just past the name *where it
    /// started*, which is where the next field begins even when the name ended in a pointer.
    ///
    /// Loops are impossible by construction: every pointer must land strictly before the
    /// previous jump target (the first one before `start`). A real compressor only ever points
    /// back at a name it already wrote, and that name could only point further back still, so
    /// honest packets always satisfy this and a crafted cycle never can.
    static func readName(_ bytes: [UInt8], at start: Int) -> (labels: [[UInt8]], end: Int)? {
        var labels: [[UInt8]] = []
        var position = start
        var end: Int?
        var limit = start
        var wireLength = 1
        var hops = 0
        while true {
            guard position >= 0, position < bytes.count else { return nil }
            let length = Int(bytes[position])
            switch length & 0xC0 {
            case 0x00:
                if length == 0 { return (labels, end ?? position + 1) }
                guard position + 1 + length <= bytes.count else { return nil }
                wireLength += length + 1
                guard wireLength <= maxNameLength else { return nil }
                labels.append(Array(bytes[(position + 1)..<(position + 1 + length)]))
                position += 1 + length
            case 0xC0:
                guard position + 1 < bytes.count else { return nil }
                let target = (length & 0x3F) << 8 | Int(bytes[position + 1])
                guard target < limit, hops < maxPointerHops else { return nil }
                hops += 1
                if end == nil { end = position + 2 }
                limit = target
                position = target
            default:
                // 0x40 and 0x80 are the extended and reserved label types (RFC 6891 §5):
                // nothing sends them, so they are read as malformed.
                return nil
            }
        }
    }

    /// The labels as a lookup name: ASCII lowercased, joined by dots, no trailing dot, `""` for
    /// the root. `nil` when a label itself contains a dot, which would make the text form
    /// ambiguous (`a.b` as one label would match the rules for `b`).
    static func nameString(_ labels: [[UInt8]]) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(labels.reduce(0) { $0 + $1.count + 1 })
        for (index, label) in labels.enumerated() {
            if index > 0 { out.append(dot) }
            for byte in label {
                guard byte != dot else { return nil }
                out.append(lowercased(byte))
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func lowercased(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? byte | 0x20 : byte
    }

    /// Uncompressed wire form of already-read labels.
    static func encodeLabels(_ labels: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        for label in labels {
            out.append(UInt8(label.count))
            out.append(contentsOf: label)
        }
        out.append(0)
        return out
    }

    /// Uncompressed wire form of a dotted name; `""` and `"."` are the root. `nil` for an
    /// empty label, a label over 63 bytes or a name over 255 bytes.
    static func encodeName(_ name: String) -> [UInt8]? {
        var text = Array(name.utf8)
        if text.last == dot { text.removeLast() }
        if text.isEmpty { return [0] }
        let labels = text.split(separator: dot, omittingEmptySubsequences: false)
        var out: [UInt8] = []
        for label in labels {
            guard (1...63).contains(label.count) else { return nil }
            out.append(UInt8(label.count))
            out.append(contentsOf: label)
        }
        out.append(0)
        return out.count <= maxNameLength ? out : nil
    }

    /// The fixed part of one resource record and where its data lies.
    struct RecordHeader {
        let labels: [[UInt8]]
        let type: UInt16
        let qclass: UInt16
        let ttlOffset: Int
        let ttl: UInt32
        let rdataStart: Int
        let rdataEnd: Int
    }

    static func readRecord(_ bytes: [UInt8], at start: Int) -> RecordHeader? {
        guard let (labels, nameEnd) = readName(bytes, at: start),
              let type = u16(bytes, nameEnd),
              let qclass = u16(bytes, nameEnd + 2),
              let ttl = u32(bytes, nameEnd + 4),
              let length = u16(bytes, nameEnd + 8) else { return nil }
        let rdataStart = nameEnd + 10
        let rdataEnd = rdataStart + Int(length)
        guard rdataEnd <= bytes.count else { return nil }
        return RecordHeader(
            labels: labels, type: type, qclass: qclass, ttlOffset: nameEnd + 4, ttl: ttl,
            rdataStart: rdataStart, rdataEnd: rdataEnd
        )
    }

    /// Skips the question section, returning the offset of the first answer record.
    static func skipQuestions(_ bytes: [UInt8], count: Int, from start: Int) -> Int? {
        var position = start
        for _ in 0..<count {
            guard let (_, end) = readName(bytes, at: position), end + 4 <= bytes.count else { return nil }
            position = end + 4
        }
        return position
    }
}
