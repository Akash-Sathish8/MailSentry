import Foundation

/// Minimal store-only (no compression) ZIP writer — just enough to produce a
/// valid `.mcpb` extension bundle for Claude Desktop. Hand-written like the
/// MIME/IMAP/SMTP layers: a narrow, auditable subset beats a dependency.
enum ZipWriter {
    static func archive(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        var count: UInt16 = 0

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(out.count)

            // Local file header: store method, zeroed DOS time (determinism —
            // the archive's bytes depend only on its contents).
            out.append(le32(0x0403_4B50))
            out.append(le16(20))            // version needed
            out.append(le16(0))             // flags
            out.append(le16(0))             // method: store
            out.append(le16(0))             // mod time
            out.append(le16(0))             // mod date
            out.append(le32(crc))
            out.append(le32(size))          // compressed == uncompressed
            out.append(le32(size))
            out.append(le16(UInt16(nameBytes.count)))
            out.append(le16(0))             // extra length
            out.append(nameBytes)
            out.append(entry.data)

            central.append(le32(0x0201_4B50))
            central.append(le16(20))        // version made by
            central.append(le16(20))        // version needed
            central.append(le16(0))         // flags
            central.append(le16(0))         // method
            central.append(le16(0))         // mod time
            central.append(le16(0))         // mod date
            central.append(le32(crc))
            central.append(le32(size))
            central.append(le32(size))
            central.append(le16(UInt16(nameBytes.count)))
            central.append(le16(0))         // extra
            central.append(le16(0))         // comment
            central.append(le16(0))         // disk number
            central.append(le16(0))         // internal attrs
            central.append(le32(0))         // external attrs
            central.append(le32(offset))
            central.append(nameBytes)
            count += 1
        }

        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x0605_4B50))       // end of central directory
        out.append(le16(0))                 // disk number
        out.append(le16(0))                 // central dir disk
        out.append(le16(count))
        out.append(le16(count))
        out.append(le32(UInt32(central.count)))
        out.append(le32(centralOffset))
        out.append(le16(0))                 // comment length
        return out
    }

    private static func le16(_ value: UInt16) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func le32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1
        }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}
