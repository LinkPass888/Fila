// SPDX-License-Identifier: GPL-3.0-or-later
import CFilaEscape
import Darwin
import FilaLog
import Foundation

/// The sandbox escape used for file access.
public enum ExploitBackend: String, CaseIterable, Sendable, Identifiable {
    case hotd0g
    case worseQuery

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hotd0g: "hotd0g"
        case .worseQuery: "worse_query"
        }
    }

    /// Whether this escape can run on the given system version.
    public func isSupported(on version: OperatingSystemVersion) -> Bool {
        guard SandboxEscapeSupport.isSystemSupported(version) else { return false }
        switch self {
        case .hotd0g: return true
        case .worseQuery:
            if version.majorVersion >= 27 { return version.minorVersion <= 3 }
            return version.majorVersion >= 26
        }
    }

    public static func supported(on version: OperatingSystemVersion) -> [ExploitBackend] {
        allCases.filter { $0.isSupported(on: version) }
    }
}

/// How the sandboxed IPA chooses between the escape backends.
public enum SandboxEscapeMode: String, CaseIterable, Sendable, Identifiable {
    /// Try worse_query first and fall back to hotd0g when it fails.
    case automatic
    /// Try hotd0g first and fall back to worse_query when hotd0g fails,
    /// including when it has no FileProvider carrier.
    case preferHotd0g
    /// Use only worse_query and never fall back to hotd0g where worse_query
    /// is available. Systems without worse_query only have hotd0g.
    case worseQueryOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .preferHotd0g: "Prefer hotd0g"
        case .worseQueryOnly: "Only worse_query"
        }
    }

    /// Backends to try in order on the given system version.
    public func backends(on version: OperatingSystemVersion) -> [ExploitBackend] {
        guard SandboxEscapeSupport.isSystemSupported(version) else { return [] }
        let hotd0g = ExploitBackend.hotd0g.isSupported(on: version)
        let worseQuery = ExploitBackend.worseQuery.isSupported(on: version)
        switch self {
        case .automatic:
            if worseQuery { return hotd0g ? [.worseQuery, .hotd0g] : [.worseQuery] }
            return hotd0g ? [.hotd0g] : []
        case .preferHotd0g:
            if hotd0g { return worseQuery ? [.hotd0g, .worseQuery] : [.hotd0g] }
            return worseQuery ? [.worseQuery] : []
        case .worseQueryOnly:
            if worseQuery { return [.worseQuery] }
            // worse_query does not exist before iOS 26, so hotd0g is the only
            // escape available there.
            return hotd0g ? [.hotd0g] : []
        }
    }
}

/// A held sandbox extension. hotd0g extensions stay consumed for the process
/// lifetime and worse_query handles are cached until the backend switches, so
/// releasing a handle is a no-op; the type exists for API symmetry and for
/// callers that want to scope a grant.
public final class SandboxAccessHandle {
    private var releaseHandler: (() -> Void)?

    public init(_ releaseHandler: (() -> Void)? = nil) {
        self.releaseHandler = releaseHandler
    }

    public func release() {
        let handler = releaseHandler
        releaseHandler = nil
        handler?()
    }

    deinit { release() }
}

/// The single place that asks a sandbox escape for access to a path.
///
/// Every file operation first calls `acquire(path:create:)`; the escape method
/// is chosen in Settings and stored in UserDefaults. Grants are serialized
/// with an `NSLock` that is never held across an `await`.
public enum SandboxAccess {
    public static let modeDefaultsKey = "wiki.qaq.fila.sandboxEscape.mode"
    public static let backendDefaultsKey = "wiki.qaq.fila.sandboxEscape.backend"

    public static var mode: SandboxEscapeMode {
        get {
            let defaults = UserDefaults.standard
            if let raw = defaults.string(forKey: modeDefaultsKey),
               let stored = SandboxEscapeMode(rawValue: raw) {
                return stored
            }
            // Migrate the old direct backend choice into the closest method.
            if let legacyRaw = defaults.string(forKey: backendDefaultsKey),
               let legacy = ExploitBackend(rawValue: legacyRaw) {
                switch legacy {
                case .hotd0g: return .preferHotd0g
                case .worseQuery: return .worseQueryOnly
                }
            }
            return .automatic
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: modeDefaultsKey)
            UserDefaults.standard.removeObject(forKey: backendDefaultsKey)
            resetGrantCache()
        }
    }

    /// Whether the selected method has at least one backend on this system.
    public static var isAvailable: Bool {
        !mode.backends(on: SandboxEscapeSupport.currentVersion).isEmpty
    }

    // Serializes grants for both backends: worse_query swaps the App Group
    // cache symlink, and hotd0g shares one XPC connection.
    private static let lock = NSLock()
    // Paths already granted through hotd0g in this process. A directory grant
    // covers its whole subtree, so descendants are covered as well.
    private static var hotd0gGranted: Set<String> = []
    // Paths already granted through worse_query and the handles that keep the
    // extensions alive until the backend switches or the process exits.
    private static var worseQueryGranted: Set<String> = []
    private static var worseQueryHandles: [Int64] = []
    // The process signature is immutable; avoid parsing it for every candidate.
    private static let signedGroups: [String] = GestaltAppGroupResolver.usableAppGroups()

    private static let hotd0gRoots = [
        "/private/var/mobile/Library",
        "/private/var/mobile/Containers",
        "/private/var/mobile/Media",
    ]

    public static func acquire(path: String, create: Bool) throws -> SandboxAccessHandle {
        guard path.hasPrefix("/") else { throw WorseQueryError.invalidPath }
        let candidates = mode.backends(on: SandboxEscapeSupport.currentVersion)
        guard !candidates.isEmpty else {
            throw WorseQueryError.unsupportedSystem
        }
        var lastError: Error = WorseQueryError.unsupportedSystem
        for (index, candidate) in candidates.enumerated() {
            do {
                let handle = try acquire(path: path, create: create, using: candidate)
                if index > 0 {
                    FilaLog.verbose("sandbox escape: \(candidate.title) granted \(path) after fallback")
                }
                return handle
            } catch {
                lastError = error
                if index + 1 < candidates.count {
                    let next = candidates[index + 1].title
                    FilaLog.verbose("sandbox escape: \(candidate.title) failed for \(path): \(error.localizedDescription); trying \(next)")
                }
            }
        }
        throw lastError
    }

    private static func acquire(path: String, create: Bool, using backend: ExploitBackend) throws -> SandboxAccessHandle {
        switch backend {
        case .hotd0g:
            return try acquireWithHotd0g(path: path, create: create)
        case .worseQuery:
            return try acquireWithWorseQuery(path: path, create: create)
        }
    }

    /// Drops the per-process grant cache and releases any worse_query handles,
    /// for a user-driven retry after a backend switch.
    public static func resetGrantCache() {
        lock.lock()
        hotd0gGranted.removeAll()
        worseQueryGranted.removeAll()
        let handles = worseQueryHandles
        worseQueryHandles.removeAll()
        lock.unlock()
        for handle in handles { worse_query_release(handle) }
    }

    // MARK: - hotd0g

    /// hotd0g resolves the path through the VoiceShortcuts XPC chain: paths
    /// under Library are granted by inode, containers and Media through the
    /// PhotosFileProvider traversal, anything else by bookmark. A token from
    /// blobswap covering the path skips the XPC chain entirely.
    private static func acquireWithHotd0g(path: String, create: Bool) throws -> SandboxAccessHandle {
        let normalized = normalizePrivatePath(path)
        lock.lock()
        defer { lock.unlock() }

        // An external blobswap token covering this path lets every open below
        // it succeed without the hotd0g XPC chain.
        if SandboxTokenStore.hasTokenCoverage(for: normalized), canOpen(normalized) {
            return SandboxAccessHandle()
        }
        if isGranted(normalized, in: hotd0gGranted) {
            return SandboxAccessHandle()
        }

        // Library, Containers and Media are granted once at their root: the
        // Library inode grant and the Containers/Media traversal grants cover
        // the whole subtree, so every descendant opens without another grant.
        if let root = hotd0gRoot(containing: normalized) {
            let result = hd_grant_path(root)
            if bool(result, "ok") {
                hotd0gGranted.insert(root)
                FilaLog.info("sandbox escape: hotd0g granted \(root)")
                return SandboxAccessHandle()
            }
        }

        var granted = normalized
        var result = hd_grant_path(normalized)
        if !bool(result, "ok"), create, !FileManager.default.fileExists(atPath: normalized) {
            // The target does not exist yet: grant its nearest existing
            // ancestor instead.
            var ancestor = (normalized as NSString).deletingLastPathComponent
            while ancestor != "/", !FileManager.default.fileExists(atPath: ancestor) {
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
            if SandboxTokenStore.hasTokenCoverage(for: ancestor), canOpen(ancestor) {
                return SandboxAccessHandle()
            }
            if ancestor != normalized {
                result = hd_grant_path(ancestor)
                if bool(result, "ok") { granted = ancestor }
            }
        }
        guard bool(result, "ok") else {
            let stage = string(result, "stage") ?? "?"
            let detail = string(result, "detail") ?? "access was not granted"
            FilaLog.warning("sandbox escape: hotd0g grant failed for \(normalized) (stage \(stage)): \(detail)")
            throw WorseQueryError.hotd0gFailed("\(stage): \(detail)")
        }
        if !create, !FileManager.default.fileExists(atPath: normalized) {
            throw WorseQueryError.missingPath
        }
        hotd0gGranted.insert(normalized)
        hotd0gGranted.insert(granted)
        if let grantedPath = string(result, "path"), !grantedPath.isEmpty {
            hotd0gGranted.insert(normalizePrivatePath(grantedPath))
        }
        FilaLog.info("sandbox escape: hotd0g granted \(granted)")
        return SandboxAccessHandle()
    }

    private static func hotd0gRoot(containing path: String) -> String? {
        for root in hotd0gRoots where path == root || path.hasPrefix(root + "/") {
            return root
        }
        return nil
    }

    private static func isGranted(_ path: String, in granted: Set<String>) -> Bool {
        if granted.contains(path) { return true }
        for root in granted {
            if root == "/" { return true }
            if path.hasPrefix(root + "/") { return true }
        }
        return false
    }

    private static func normalizePrivatePath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized == "/var" {
            normalized = "/private/var"
        } else if normalized.hasPrefix("/var/") {
            normalized = "/private" + normalized
        }
        return normalized
    }

    private static func canOpen(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    private static func bool(_ dictionary: [String: Any], _ key: String) -> Bool {
        guard let value = dictionary[key] else { return false }
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        if let integer = value as? Int { return integer != 0 }
        return false
    }

    private static func string(_ dictionary: [String: Any], _ key: String) -> String? {
        dictionary[key] as? String
    }

    // MARK: - worse_query

    private static func acquireWithWorseQuery(path: String, create: Bool) throws -> SandboxAccessHandle {
        let cacheKey = normalizePrivatePath(path)
        lock.lock()
        defer { lock.unlock() }
        if isGranted(cacheKey, in: worseQueryGranted) {
            return SandboxAccessHandle()
        }
        let groups = signedGroups
        guard !groups.isEmpty else { throw WorseQueryError.missingAppGroup }
        var queryPath = cacheKey
        if queryPath.hasPrefix("/private/var/") {
            queryPath.removeFirst("/private".count)
        }
        var failure: Int64 = -1
        for group in groups {
            let result = worse_query(queryPath, group, false, true)
            if result >= 0 {
                // Existence is checked after acquiring access, since sandbox
                // stat can fail before the extension is consumed.
                if !create, !FileManager.default.fileExists(atPath: path) {
                    worse_query_release(result)
                    throw WorseQueryError.missingPath
                }
                worseQueryHandles.append(result)
                worseQueryGranted.insert(cacheKey)
                FilaLog.info("sandbox escape: worse_query granted \(cacheKey)")
                return SandboxAccessHandle()
            }
            failure = result
        }
        throw WorseQueryError.from(failure)
    }
}
