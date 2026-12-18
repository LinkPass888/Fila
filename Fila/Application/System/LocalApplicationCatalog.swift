import FilaBackendKit
import FilaClient
import FilaProtocol
import Foundation

/// Fallback application decoration for the sandboxed IPA, where the
/// FilaApplications backend module is not embedded. It maps app data
/// containers through the LaunchServices database (falling back to container
/// metadata and preferences filenames) and reads bundle Info.plist files
/// through the local file session, so it works with whichever sandbox escape
/// is active.
@MainActor
final class LocalApplicationCatalog {
    static let shared = LocalApplicationCatalog()

    static let dataRoot = "/var/mobile/Containers/Data/Application"
    static let daemonRoot = "/var/mobile/Containers/Data/InternalDaemon"
    static let pluginRoot = "/var/mobile/Containers/Data/PluginKitPlugin"
    static let appGroupRoot = "/var/mobile/Containers/Shared/AppGroup"
    static let dataRoots: Set<String> = [dataRoot, daemonRoot, pluginRoot, appGroupRoot]
    static let bundleRoot = "/var/containers/Bundle/Application"

    private struct AppInfo {
        let bundleIdentifier: String
        let name: String?
        let bundlePath: String
    }

    private var containerIdentifiers: [String: String] = [:]
    private var unresolvedContainers: Set<String> = []
    private var containerApps: [String: AppInfo] = [:]
    private var bundleInfos: [String: AppInfo] = [:]
    private var appsByID: [String: AppInfo] = [:]
    private var decorationsByPath: [String: FolderDecoration] = [:]
    private var storeSnapshot: LocalLaunchServicesSnapshot?
    private var lastStoreAttempt: Date?
    private var bundleScanAttempt: Date?
    private var bundleScanTask: Task<Void, Never>?

    var isEnabled: Bool { SandboxEscape.isEnabled }

    func decorations(
        in directory: String,
        entries: [(name: String, isDirectory: Bool)],
    ) async -> [String: FolderDecoration] {
        guard isEnabled else { return [:] }
        let root = Self.displayPath(directory)
        let rootPath = directory.hasSuffix("/") && directory.count > 1 ? String(directory.dropLast()) : directory
        var result: [String: FolderDecoration] = [:]

        if Self.dataRoots.contains(root) {
            await loadStoreIfNeeded()
            let directories = entries.filter { $0.isDirectory }
            // Resolve containers concurrently: a sequential metadata and
            // preferences probe per container leaves most rows undecorated
            // (no bundle identifier, no icon) for a long time in a root
            // with hundreds of containers.
            let resolved = await withTaskGroup(
                of: (name: String, path: String, identifier: String?).self,
            ) { group in
                for entry in directories {
                    let path = rootPath + "/" + entry.name
                    group.addTask { [self] in
                        (entry.name, path, await containerIdentifier(at: path))
                    }
                }
                var collected: [(name: String, path: String, identifier: String?)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            guard !Task.isCancelled else { return result }
            for item in resolved {
                guard let identifier = item.identifier else { continue }
                let decoration = FolderDecoration(
                    name: identifier,
                    detail: applicationName(for: identifier),
                    applicationIdentifier: identifier,
                )
                result[item.name] = decoration
                decorationsByPath[Self.displayPath(item.path)] = decoration
            }
            return result
        }

        if root == Self.bundleRoot {
            let directories = entries.filter { $0.isDirectory }
            let resolved = await withTaskGroup(
                of: (name: String, path: String, app: AppInfo?).self,
            ) { group in
                for entry in directories {
                    let path = rootPath + "/" + entry.name
                    group.addTask { [self] in
                        (entry.name, path, await appInfo(inContainer: path))
                    }
                }
                var collected: [(name: String, path: String, app: AppInfo?)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            guard !Task.isCancelled else { return result }
            for item in resolved {
                guard let app = item.app else { continue }
                let decoration = FolderDecoration(
                    name: app.name ?? app.bundleIdentifier,
                    detail: app.bundleIdentifier,
                    applicationIdentifier: app.bundleIdentifier,
                )
                result[item.name] = decoration
                decorationsByPath[Self.displayPath(item.path)] = decoration
                decorationsByPath[Self.displayPath(app.bundlePath)] = decoration
            }
            return result
        }

        let appEntries = entries.filter {
            $0.isDirectory && $0.name.lowercased().hasSuffix(".app")
        }
        for entry in appEntries {
            guard !Task.isCancelled else { return result }
            let path = rootPath + "/" + entry.name
            let info = await appInfo(inBundle: path)
            let identifier = info?.bundleIdentifier ?? entry.name
            let decoration = FolderDecoration(
                name: info?.name ?? identifier,
                detail: identifier,
                applicationIdentifier: identifier,
            )
            result[entry.name] = decoration
            decorationsByPath[Self.displayPath(path)] = decoration
        }
        return result
    }

    /// Bundle path for an identifier, scanning the bundle root once.
    /// LSApplicationProxy does not hand the path to a sandboxed process,
    /// so the icon renderer needs it from here.
    func bundlePath(for identifier: String) async -> String? {
        if let info = appsByID[identifier] { return info.bundlePath }
        guard isEnabled else { return nil }
        if let bundleScanTask {
            await bundleScanTask.value
        } else if bundleScanAttempt == nil || Date().timeIntervalSince(bundleScanAttempt!) >= 60 {
            bundleScanAttempt = Date()
            let task = Task { [self] in await scanBundles() }
            bundleScanTask = task
            await task.value
            bundleScanTask = nil
        }
        return appsByID[identifier]?.bundlePath
    }

    private func scanBundles() async {
        let containers = await entries(in: Self.bundleRoot).filter { $0.kind == .directory }
        await withTaskGroup(of: Void.self) { group in
            for container in containers {
                let path = Self.bundleRoot + "/" + container.name
                group.addTask { [self] in _ = await appInfo(inContainer: path) }
            }
        }
    }

    func decorationLookup() -> (String) -> FolderDecoration? {
        let snapshot = decorationsByPath
        return { path in snapshot[Self.displayPath(path)] }
    }

    private func loadStoreIfNeeded() async {
        guard storeSnapshot == nil else { return }
        // A failed load (escape not ready yet, database unreadable) must not
        // disable the mapping for the rest of the session; retry, but at
        // most once a minute so a missing database is not re-probed on
        // every listing.
        if let lastStoreAttempt, Date().timeIntervalSince(lastStoreAttempt) < 60 { return }
        lastStoreAttempt = Date()
        let daemonRoot = Self.daemonRoot
        let daemons = await entries(in: daemonRoot)
        var candidates: [(path: String, modified: Double, size: Int64)] = []
        for daemon in daemons where daemon.kind == .directory {
            let caches = daemonRoot + "/" + daemon.name + "/Library/Caches"
            let items = await entries(in: caches)
            for item in items where item.kind == .regular {
                guard item.name.hasPrefix("com.apple.LaunchServices-"),
                      item.name.hasSuffix(".csstore") else { continue }
                candidates.append((caches + "/" + item.name, item.modified, item.size))
            }
        }
        guard let best = candidates.max(by: { ($0.modified, $0.size) < ($1.modified, $1.size) }) else { return }
        guard let data = try? await FileSession.shared.read(best.path, limit: 64 * 1024 * 1024) else { return }
        let parsed = await Task.detached(priority: .utility) {
            LocalLaunchServicesStore.parse(data)
        }.value
        if let parsed {
            storeSnapshot = parsed
            // Containers that failed to resolve before the database was
            // available get another chance now that it is.
            unresolvedContainers.removeAll()
        }
    }

    private func applicationName(for identifier: String) -> String? {
        if let name = appsByID[identifier]?.name { return name }
        if let name = storeSnapshot?.displayNames[identifier] { return name }
        return storeSnapshot?.bundleNames[identifier]
    }

    private func containerIdentifier(at path: String) async -> String? {
        if let identifier = storeSnapshot?.containers[Self.displayPath(path)] { return identifier }
        if let cached = containerIdentifiers[path] { return cached }
        if unresolvedContainers.contains(path) { return nil }

        var identifier = await metadataIdentifier(at: path)
        if identifier == nil {
            identifier = await preferencesIdentifier(at: path)
        }
        if let identifier {
            containerIdentifiers[path] = identifier
            return identifier
        }
        // Only remember failures once the LaunchServices database has had
        // its chance; before that a failure may just mean the escape or
        // the database was not ready yet.
        if storeSnapshot != nil { unresolvedContainers.insert(path) }
        return nil
    }

    private func metadataIdentifier(at path: String) async -> String? {
        let metadataPath = path + "/.com.apple.mobile_container_manager.metadata.plist"
        guard let data = try? await FileSession.shared.read(metadataPath, limit: 64 * 1024),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return nil }
        // iOS 26/27 dropped MCMMetadataIdentifier for app containers, but
        // daemon and plugin containers may still carry the identifier
        // under another key; accept any bundle-identifier-shaped value.
        if let identifier = (plist["MCMMetadataIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !identifier.isEmpty
        {
            return identifier
        }
        return plist.values
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(Self.looksLikeBundleIdentifier)
            .sorted()
            .first
    }

    private func preferencesIdentifier(at path: String) async -> String? {
        let preferences = await entries(in: path + "/Library/Preferences")
        let names = preferences
            .filter { $0.kind == .regular && $0.name.hasSuffix(".plist") && !$0.name.hasPrefix(".") }
            .map { ($0.name as NSString).deletingPathExtension }
            .filter(Self.looksLikeBundleIdentifier)
            .sorted()
        if let name = names.first { return name }
        for directory in ["", "/Library/Caches", "/Library/Application Support", "/Library/HTTPStorages", "/Library/WebKit", "/Library/SplashBoard/Snapshots"] {
            let items = await entries(in: path + directory)
            if let match = items
                .filter({ $0.kind == .directory && Self.looksLikeBundleIdentifier($0.name) })
                .map(\.name)
                .sorted()
                .first {
                return match
            }
        }
        return nil
    }

    private static func looksLikeBundleIdentifier(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 255, value.contains("."), !value.hasPrefix(".") else {
            return false
        }
        return value.unicodeScalars.allSatisfy { Self.characterSet.contains($0) }
    }

    private static let characterSet = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_",
    )

    private func appInfo(inContainer containerPath: String) async -> AppInfo? {
        if let cached = containerApps[containerPath] { return cached }
        let items = await entries(in: containerPath)
        guard let app = items.first(where: {
            $0.kind == .directory && $0.name.lowercased().hasSuffix(".app")
        }) else { return nil }
        let bundlePath = containerPath + "/" + app.name
        let info = await appInfo(inBundle: bundlePath)
            ?? AppInfo(bundleIdentifier: (containerPath as NSString).lastPathComponent, name: nil, bundlePath: bundlePath)
        containerApps[containerPath] = info
        appsByID[info.bundleIdentifier] = info
        return info
    }

    private func appInfo(inBundle bundlePath: String) async -> AppInfo? {
        if let cached = bundleInfos[bundlePath] { return cached }
        guard let data = try? await FileSession.shared.read(bundlePath + "/Info.plist", limit: 512 * 1024),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let identifier = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !identifier.isEmpty
        else { return nil }
        let rawName: String? = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String)
        let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = AppInfo(
            bundleIdentifier: identifier,
            name: name?.isEmpty == false ? name : nil,
            bundlePath: bundlePath,
        )
        bundleInfos[bundlePath] = info
        appsByID[identifier] = info
        return info
    }

    private func entries(in directory: String) async -> [FileNode] {
        var nodes: [FileNode] = []
        var cursor: UInt64 = 0
        repeat {
            guard let page = try? await FileSession.shared.perform(retryOnDisconnect: true, {
                try await $0.list(directory: directory, cursor: cursor)
            }) else { break }
            nodes.append(contentsOf: page.entries)
            guard page.cursor != cursor else { break }
            cursor = page.cursor
        } while cursor != 0
        return nodes
    }

    static func displayPath(_ path: String) -> String {
        let path = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        return path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }
}
