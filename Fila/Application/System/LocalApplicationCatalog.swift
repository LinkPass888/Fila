import FilaBackendKit
import FilaClient
import FilaProtocol
import Foundation

/// Fallback application decoration for the sandboxed IPA, where the
/// FilaApplications backend module is not embedded. It reads container
/// metadata and bundle Info.plist files through the local file session, so it
/// works with whichever sandbox escape is active.
@MainActor
final class LocalApplicationCatalog {
    static let shared = LocalApplicationCatalog()

    static let dataRoot = "/var/mobile/Containers/Data/Application"
    static let bundleRoot = "/var/containers/Bundle/Application"

    private struct AppInfo {
        let bundleIdentifier: String
        let name: String?
        let bundlePath: String
    }

    private var containerIdentifiers: [String: String] = [:]
    private var containerApps: [String: AppInfo] = [:]
    private var bundleInfos: [String: AppInfo] = [:]
    private var appsByID: [String: AppInfo] = [:]
    private var decorationsByPath: [String: FolderDecoration] = [:]

    var isEnabled: Bool { SandboxEscape.isEnabled }

    func decorations(
        in directory: String,
        entries: [(name: String, isDirectory: Bool)],
    ) async -> [String: FolderDecoration] {
        guard isEnabled else { return [:] }
        let root = Self.displayPath(directory)
        let rootPath = directory.hasSuffix("/") && directory.count > 1 ? String(directory.dropLast()) : directory
        var result: [String: FolderDecoration] = [:]

        if root == Self.dataRoot {
            for entry in entries where entry.isDirectory {
                guard !Task.isCancelled else { return result }
                let path = rootPath + "/" + entry.name
                guard let identifier = await containerIdentifier(at: path) else { continue }
                let decoration = FolderDecoration(
                    name: identifier,
                    detail: appsByID[identifier]?.name,
                    applicationIdentifier: identifier,
                )
                result[entry.name] = decoration
                decorationsByPath[Self.displayPath(path)] = decoration
            }
            return result
        }

        if root == Self.bundleRoot {
            for entry in entries where entry.isDirectory {
                guard !Task.isCancelled else { return result }
                let path = rootPath + "/" + entry.name
                guard let app = await appInfo(inContainer: path) else { continue }
                let decoration = FolderDecoration(
                    name: app.name ?? app.bundleIdentifier,
                    detail: app.bundleIdentifier,
                    applicationIdentifier: app.bundleIdentifier,
                )
                result[entry.name] = decoration
                decorationsByPath[Self.displayPath(path)] = decoration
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

    func decorationLookup() -> (String) -> FolderDecoration? {
        let snapshot = decorationsByPath
        return { path in snapshot[Self.displayPath(path)] }
    }

    private func containerIdentifier(at path: String) async -> String? {
        if let cached = containerIdentifiers[path] { return cached }
        let metadataPath = path + "/.com.apple.mobile_container_manager.metadata.plist"
        guard let data = try? await FileSession.shared.read(metadataPath, limit: 64 * 1024),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let identifier = (plist["MCMMetadataIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !identifier.isEmpty
        else { return nil }
        containerIdentifiers[path] = identifier
        return identifier
    }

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
