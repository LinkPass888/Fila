import Darwin
import Foundation

struct LocalLaunchServicesSnapshot: Sendable {
    let containers: [String: String]
    let displayNames: [String: String]
    let bundleNames: [String: String]
}

/// Read-only parser for the LaunchServices CSStore2 ("bdsl") database kept in
/// lsd's InternalDaemon container. On iOS 26/27 the per-container metadata
/// plist no longer identifies app data folders, and LaunchServices enumeration
/// is refused to sandboxed processes, so the container path stored in each
/// bundle record is the remaining source for UUID -> bundle identifier.
enum LocalLaunchServicesStore {
    private struct Layout {
        let recordSize: Int
        let identifier: Int
        let name: Int
        let displayName: Int
        let container: Int
    }

    // Offsets are from the record body, after its 8-byte [id][size] header.
    // Keep the newer iOS 27 layouts: 27.2 grew the record and 27.3 grew it
    // again, so the layout mapping the most container paths wins.
    private static let layouts: [Layout] = [
        Layout(recordSize: 0x250, identifier: 0x0c, name: 0x6c, displayName: 0x74, container: 0x68),
        Layout(recordSize: 0x23c, identifier: 0x0c, name: 0x68, displayName: 0x70, container: 0x64),
        Layout(recordSize: 0x23c, identifier: 0x0c, name: 0x64, displayName: 0x6c, container: 0x60),
        Layout(recordSize: 0x23c, identifier: 0x08, name: 0x64, displayName: 0x6c, container: 0x60),
        Layout(recordSize: 0x25c, identifier: 0x0c, name: 0x70, displayName: 0x78, container: 0x6c),
        Layout(recordSize: 0x25c, identifier: 0x10, name: 0x70, displayName: 0x78, container: 0x6c),
        Layout(recordSize: 0x260, identifier: 0x0c, name: 0x70, displayName: 0x78, container: 0x6c),
    ]

    private static let maxStringID: UInt32 = 0x0100_0000
    private static let maxBundleRecords = 100_000
    private static let maxDecodedStrings = 200_000
    private static let maxDecodedStringBytes = 8 * 1024 * 1024
    private static let bundleIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_",
    )
    private static let packedAlphabet: [UInt8] = Array(
        "\0 abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".utf8,
    )

    static func parse(_ data: Data) -> LocalLaunchServicesSnapshot? {
        guard data.count >= 0x1000, data.count <= 64 * 1024 * 1024 else { return nil }
        return data.withUnsafeBytes { raw -> LocalLaunchServicesSnapshot? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            return parse(base: base, length: raw.count)
        }
    }

    private static func parse(base: UnsafePointer<UInt8>, length: Int) -> LocalLaunchServicesSnapshot? {
        guard length >= 0x1000,
              base[0] == 0x62, base[1] == 0x64, base[2] == 0x73, base[3] == 0x6c
        else { return nil }

        func readU32(_ offset: Int) -> UInt32 {
            UInt32(base[offset])
                | (UInt32(base[offset + 1]) << 8)
                | (UInt32(base[offset + 2]) << 16)
                | (UInt32(base[offset + 3]) << 24)
        }

        var heap = length
        if length >= 8 {
            var search = 0
            while search <= length - 8 {
                if base[search] == 0x3c,
                   base[search + 1] == 0x73,
                   base[search + 2] == 0x74,
                   base[search + 3] == 0x72,
                   base[search + 4] == 0x69,
                   base[search + 5] == 0x6e,
                   base[search + 6] == 0x67,
                   base[search + 7] == 0x3e {
                    heap = search
                    break
                }
                search += 1
            }
        }

        let layoutsBySize = Dictionary(grouping: layouts.indices, by: { layouts[$0].recordSize })
        var offsets = [[Int]](repeating: [], count: layouts.count)

        let bitCount = Int(maxStringID) / 8
        let needed = UnsafeMutablePointer<UInt8>.allocate(capacity: bitCount)
        needed.initialize(repeating: 0, count: bitCount)
        defer { needed.deallocate() }

        func bitMask(_ sid: UInt32) -> UInt8 {
            UInt8(1 << Int(sid & 7))
        }
        func markNeeded(_ reference: UInt32) {
            guard reference != 0, reference & 1 == 0 else { return }
            let sid = reference >> 2
            guard sid < maxStringID else { return }
            needed[Int(sid) >> 3] |= bitMask(sid)
        }
        func isNeeded(_ sid: UInt32) -> Bool {
            (needed[Int(sid) >> 3] & bitMask(sid)) != 0
        }

        var recordCount = 0
        var position = 0
        while position + 8 <= length {
            let size = Int(readU32(position + 4))
            if let indices = layoutsBySize[size] {
                let body = position + 8
                for index in indices {
                    let layout = layouts[index]
                    guard body + layout.recordSize <= length else { continue }
                    let idref = readU32(body + layout.identifier)
                    guard idref != 0, idref & 1 == 0, (idref >> 2) < maxStringID else { continue }
                    recordCount += 1
                    if recordCount > maxBundleRecords { return nil }
                    offsets[index].append(body)
                    markNeeded(idref)
                    markNeeded(readU32(body + layout.name))
                    markNeeded(readU32(body + layout.displayName))
                    markNeeded(readU32(body + layout.container))
                }
            }
            position += 4
        }

        var strings: [UInt32: String] = [:]
        var paths: [UInt32: String] = [:]
        var conflictingPaths = Set<UInt32>()
        var heapStrings = Set<UInt32>()
        var totalCharacters = 0

        position = 0
        while position + 8 <= length {
            let sid = readU32(position)
            if sid != 0, sid < maxStringID, isNeeded(sid) {
                let count = Int(readU32(position + 4))
                if count > 0, count < 2048, count < length - position - 8 {
                    let start = position + 8
                    var hasNul = false
                    var scan = 0
                    while scan < count {
                        if base[start + scan] == 0 {
                            hasNul = true
                            break
                        }
                        scan += 1
                    }
                    let terminated = count % 4 == 0 || base[start + count] == 0
                    if !hasNul, terminated,
                       let value = String(
                           bytes: UnsafeBufferPointer(start: base + start, count: count),
                           encoding: .utf8,
                       ) {
                        let fromHeap = position >= heap
                        let isPath = base[start] == 0x2f
                        let existing = strings[sid]
                        let skip = existing != nil && (!fromHeap || heapStrings.contains(sid)) && !isPath
                        if !skip {
                            if let container = containerPath(from: value) {
                                if let previous = paths[sid], previous != container {
                                    conflictingPaths.insert(sid)
                                } else {
                                    paths[sid] = container
                                }
                            }
                            if existing == nil || (fromHeap && !heapStrings.contains(sid)) {
                                totalCharacters += value.count
                                if strings.count >= maxDecodedStrings || totalCharacters > maxDecodedStringBytes {
                                    return nil
                                }
                                strings[sid] = value
                                if fromHeap { heapStrings.insert(sid) }
                            }
                        }
                    }
                }
            }
            position += 4
        }
        for key in conflictingPaths { paths.removeValue(forKey: key) }

        var best: LocalLaunchServicesSnapshot?
        var bestScore = 0
        for (index, layout) in layouts.enumerated() {
            var names: [String: String] = [:]
            var displayNames: [String: String] = [:]
            var containers: [String: String] = [:]
            for body in offsets[index] {
                let idref = readU32(body + layout.identifier)
                guard let identifier = decodedString(from: idref, strings: strings),
                      looksLikeBundleID(identifier)
                else { continue }
                let cref = readU32(body + layout.container)
                guard cref & 1 == 0, let container = paths[cref >> 2] else { continue }
                if let previous = containers[container], previous != identifier {
                    containers[container] = ""
                } else {
                    containers[container] = identifier
                }
                if let name = sanitizedName(decodedString(from: readU32(body + layout.name), strings: strings)) {
                    if names[identifier] == nil { names[identifier] = name }
                }
                if let display = sanitizedName(decodedString(from: readU32(body + layout.displayName), strings: strings)) {
                    if displayNames[identifier] == nil { displayNames[identifier] = display }
                }
            }
            var resolved: [String: String] = [:]
            for (container, identifier) in containers where !identifier.isEmpty {
                resolved[container] = identifier
            }
            let score = resolved.count * 1000 + min(names.count + displayNames.count, 999)
            if score > bestScore {
                bestScore = score
                best = LocalLaunchServicesSnapshot(
                    containers: resolved,
                    displayNames: displayNames,
                    bundleNames: names,
                )
            }
        }
        guard let snapshot = best, snapshot.containers.count >= 2 else { return nil }
        return snapshot
    }

    private static func decodedString(from reference: UInt32, strings: [UInt32: String]) -> String? {
        if reference & 1 == 0 {
            return strings[reference >> 2]
        }
        var packed = reference >> 2
        var bytes: [UInt8] = []
        bytes.reserveCapacity(5)
        while packed != 0, bytes.count < 5 {
            let index = Int(packed & 63)
            if index == 0 || index >= packedAlphabet.count { break }
            bytes.append(packedAlphabet[index])
            packed >>= 6
        }
        guard !bytes.isEmpty else { return nil }
        bytes.reverse()
        return String(bytes: bytes, encoding: .ascii)
    }

    private static func looksLikeBundleID(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 255, value.contains("."), !value.hasPrefix(".") else {
            return false
        }
        return value.unicodeScalars.allSatisfy { bundleIDCharacters.contains($0) }
    }

    private static func containerPath(from value: String) -> String? {
        var path = value
        if path.hasSuffix("/") { path.removeLast() }
        if path.hasPrefix("/private/var/") {
            path.removeFirst("/private".count)
        } else if !path.hasPrefix("/var/") {
            return nil
        }
        let roots = [
            "/var/mobile/Containers/Data/Application/",
            "/var/mobile/Containers/Data/InternalDaemon/",
            "/var/mobile/Containers/Data/PluginKitPlugin/",
            "/var/mobile/Containers/Shared/AppGroup/",
        ]
        guard let root = roots.first(where: { path.hasPrefix($0) }) else { return nil }
        let uuid = String(path.dropFirst(root.count))
        guard uuid.count == 36, UUID(uuidString: uuid) != nil else { return nil }
        return path
    }

    private static func sanitizedName(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256,
              !trimmed.hasPrefix("/"), !trimmed.contains(".app/"),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return trimmed
    }
}
