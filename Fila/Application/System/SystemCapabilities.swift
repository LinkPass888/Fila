import FilaBackendKit
import FilaBackendUI
import FilaClient
import Foundation

@MainActor
enum SystemCapabilities {
    static var applications: (any ApplicationCapability)? {
        BackendComposition.registry.provider((any ApplicationCapability).self)
    }

    static var applicationArtwork: (any ApplicationArtwork)? {
        if let artwork = BackendComposition.registry.provider((any ApplicationArtwork).self) {
            return artwork
        }
        return LocalApplicationArtwork.shared
    }

    static var showsApplications: Bool { applications?.isEnabled ?? LocalApplicationCatalog.shared.isEnabled }

    static var runsPrograms: Bool { FileSession.shared.hello?.isPrivileged == true }

    static func decorations(
        in directory: String,
        entries: [(name: String, isDirectory: Bool)],
    ) async -> [String: FolderDecoration] {
        if let applications, applications.isEnabled {
            return await applications.decorations(in: directory, entries: entries)
        }
        return await LocalApplicationCatalog.shared.decorations(in: directory, entries: entries)
    }

    static func decorationLookup() async -> (String) -> FolderDecoration? {
        if let applications, applications.isEnabled {
            return await applications.decorationLookup()
        }
        return LocalApplicationCatalog.shared.decorationLookup()
    }
}
