import Foundation

/// Limit furniture imports to static, stored USDZ packages. Never extract entries
/// or honor an embedded file name as a local path.
public enum AssetArchive {
    public enum Issue: Error, LocalizedError {
        case size, package, model
        public var errorDescription: String? {
            switch self {
            case .size: return "Choose a static USDZ under 32 MiB with up to 64 files and 16 MiB per texture."
            case .package: return "Choose an unencrypted, self-contained USDZ with a USD root and PNG or JPEG textures."
            case .model: return "Could not determine usable dimensions. Use a model between 1 cm and 20 m per axis."
            }
        }
    }

    public static let maxBytes = 32 * 1024 * 1024

    public static func validate(_ data: Data, texture: (Data) throws -> Void = { _ in }) throws {
        guard data.startIndex == 0, (86...maxBytes).contains(data.count) else { throw Issue.size }
        func word(_ i: Int) -> Int {
            Int(data[i]) | Int(data[i + 1]) << 8
        }
        func dword(_ i: Int) -> Int {
            word(i) | word(i + 2) << 16
        }
        let end = data.count - 22
        guard dword(end) == 0x06054b50, word(end + 20) == 0,
              dword(end + 4) == 0, word(end + 8) == word(end + 10) else { throw Issue.package }
        let count = word(end + 10)
        guard (1...64).contains(count) else { throw Issue.size }
        var central = dword(end + 16)
        guard central + dword(end + 12) == end else { throw Issue.package }
        let payloadEnd = central
        var names = Set<String>()
        var expected = 0
        for i in 0..<count {
            guard central + 46 <= end, dword(central) == 0x02014b50 else { throw Issue.package }
            let local = dword(central + 42)
            let size = dword(central + 20)
            let nameLength = word(central + 28)
            let flags = word(central + 8)
            guard local == expected, local + 30 <= payloadEnd, dword(local) == 0x04034b50,
                  flags & ~0x800 == 0, flags == word(local + 6),
                  word(local + 8) == 0, word(central + 10) == 0, size > 0,
                  dword(local + 18) == size, dword(local + 22) == size, dword(central + 24) == size,
                  nameLength == word(local + 26), nameLength > 0, central + 46 + nameLength <= end else {
                throw Issue.package
            }

            let start = local + 30 + nameLength + word(local + 28)
            expected = start + size
            guard start % 64 == 0, expected <= payloadEnd else { throw Issue.package }
            let path = data[(local + 30)..<(local + 30 + nameLength)]
            guard path.elementsEqual(data[(central + 46)..<(central + 46 + nameLength)]),
                  let file = String(data: path, encoding: .utf8),
                  !file.hasPrefix("/"), !file.contains(".."), !file.contains("\\"),
                  !file.contains(":"), !file.contains("\0"), names.insert(file).inserted else { throw Issue.package }
            let ext = (file as NSString).pathExtension.lowercased()
            if !["usd", "usda", "usdc"].contains(ext) {
                guard i > 0, ["jpg", "jpeg", "png"].contains(ext) else { throw Issue.package }
                guard size <= 16 * 1024 * 1024 else { throw Issue.size }
                try texture(data.subdata(in: start..<expected))
            }
            central += 46 + nameLength + word(central + 30) + word(central + 32)
        }
        guard central == end, expected == payloadEnd else { throw Issue.package }
    }
}
