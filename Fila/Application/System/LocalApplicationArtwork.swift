import FilaBackendUI
import UIKit

/// Application artwork for the sandboxed IPA: the generic application icon
/// for every container. Resolving real icons needs the app bundle, which
/// the sandbox escape cannot reach under /var/containers/Bundle, and the
/// system icon services only hand a sandboxed process the placeholder.
@MainActor
final class LocalApplicationArtwork: ApplicationArtwork {
    static let shared = LocalApplicationArtwork()

    var placeholder: UIImage? {
        FilePresentation.image(for: .artwork("application"))
    }

    func cachedIcon(for identifier: String?) -> UIImage? {
        placeholder
    }

    func icon(for identifier: String?) async -> UIImage? {
        placeholder
    }
}
