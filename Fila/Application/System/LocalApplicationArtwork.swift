import Darwin
import FilaBackendUI
import ObjectiveC
import UIKit

/// Fallback application icon renderer for the sandboxed IPA. IconServices can
/// resolve an installed app's icon by bundle identifier without the
/// FilaApplications module (which is not embedded in the IPA).
@MainActor
final class LocalApplicationArtwork: ApplicationArtwork {
    static let shared = LocalApplicationArtwork()

    private let icons = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    var placeholder: UIImage? {
        FilePresentation.image(for: .artwork("application"))
    }

    func cachedIcon(for identifier: String?) -> UIImage? {
        guard let identifier else { return placeholder }
        return icons.object(forKey: identifier as NSString)
    }

    func icon(for identifier: String?) async -> UIImage? {
        guard let identifier else { return placeholder }
        if let image = icons.object(forKey: identifier as NSString) { return image }
        // A folder listing asks for the same icon from many cells at once;
        // share one render per identifier instead of racing IconServices.
        if let pending = inFlight[identifier] { return await pending.value ?? placeholder }
        let scale = Self.displayScale
        let render = Task.detached(priority: .userInitiated) {
            LocalApplicationIconRenderer.image(for: identifier, scale: scale)
        }
        inFlight[identifier] = render
        let image = await render.value
        inFlight[identifier] = nil
        if let image { icons.setObject(image, forKey: identifier as NSString) }
        return image ?? placeholder
    }

    private static var displayScale: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return max(scene?.traitCollection.displayScale ?? UITraitCollection.current.displayScale, 1)
    }
}

@objc private protocol PrivateApplicationIcon {
    static func _applicationIconImageForBundleIdentifier(
        _ identifier: String, format: Int32, scale: CGFloat,
    ) -> UIImage?
}

@objc private protocol SystemIcon {
    init?(bundleIdentifier: String)
    func prepareImage(forDescriptor descriptor: AnyObject) -> NSObject?
}

@objc private protocol SystemIconDescriptor {
    init?(size: CGSize, scale: CGFloat)
    var shouldApplyMask: Bool { get set }
}

@objc private protocol SystemIconImage {
    var cgImage: CGImage? { get }
    @objc(CGImage) var legacyCGImage: CGImage? { get }
}

private enum LocalApplicationIconRenderer {
    private static let isAvailable = dlopen(
        "/System/Library/PrivateFrameworks/IconServices.framework/IconServices",
        RTLD_NOW,
    ) != nil

    // IconServices renders are serialized: a listing full of containers
    // otherwise fires hundreds of concurrent renders and many come back
    // empty. The generic placeholder IconServices returns for identifiers
    // it does not know is fingerprinted once per scale so extension and
    // daemon identifiers can fall back to their host application's icon.
    private static let lock = NSLock()
    private static var placeholderFingerprints: [CGFloat: Set<Data>] = [:]

    static func image(for identifier: String, scale: CGFloat) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        var candidate = identifier
        while true {
            if let image = renderCandidate(candidate, scale: scale),
               !isPlaceholder(image, scale: scale)
            {
                return image
            }
            let components = candidate.split(separator: ".")
            guard components.count > 2 else { return nil }
            candidate = components.dropLast().joined(separator: ".")
        }
    }

    private static func isPlaceholder(_ image: UIImage, scale: CGFloat) -> Bool {
        if placeholderFingerprints[scale] == nil {
            // Each render path has its own generic placeholder; fingerprint
            // both from an identifier that cannot exist.
            let unknown = "wiki.qaq.fila.no-such-application"
            placeholderFingerprints[scale] = Set(
                [privateIcon(unknown, scale: scale)?.pngData(), render(unknown, scale: scale)?.pngData()]
                    .compactMap { $0 },
            )
        }
        guard let data = image.pngData() else { return false }
        return placeholderFingerprints[scale]?.contains(data) == true
    }

    // ISIcon renders from the app bundle itself, which the sandbox cannot
    // read for user apps under /var/containers, so it returns the generic
    // placeholder for everything but system apps. UIKit's private lookup
    // is served by iconservicesd and resolves user apps too; ISIcon stays
    // as the fallback for identifiers the private lookup does not know.
    private static func renderCandidate(_ identifier: String, scale: CGFloat) -> UIImage? {
        if let image = privateIcon(identifier, scale: scale),
           !isPlaceholder(image, scale: scale)
        {
            return image
        }
        return render(identifier, scale: scale)
    }

    private static func privateIcon(_ identifier: String, scale: CGFloat) -> UIImage? {
        let selector = #selector(PrivateApplicationIcon._applicationIconImageForBundleIdentifier(_:format:scale:))
        guard UIImage.responds(to: selector) else { return nil }
        return unsafeBitCast(UIImage.self, to: PrivateApplicationIcon.Type.self)
            ._applicationIconImageForBundleIdentifier(identifier, format: 0, scale: scale)
    }

    private static func render(_ identifier: String, scale: CGFloat) -> UIImage? {
        autoreleasepool {
            guard isAvailable,
                  let iconClass = NSClassFromString("ISIcon"),
                  let descriptorClass = NSClassFromString("ISImageDescriptor"),
                  let icon = unsafeBitCast(iconClass, to: SystemIcon.Type.self).init(bundleIdentifier: identifier),
                  let descriptor = unsafeBitCast(descriptorClass, to: SystemIconDescriptor.Type.self)
                  .init(size: CGSize(width: 60, height: 60), scale: scale)
            else { return nil }
            descriptor.shouldApplyMask = true
            guard let rendered = icon.prepareImage(forDescriptor: descriptor) else { return nil }
            let image = unsafeBitCast(rendered, to: SystemIconImage.self)
            let cgImage: CGImage? = if rendered.responds(to: #selector(getter: SystemIconImage.cgImage)) {
                image.cgImage
            } else if rendered.responds(to: #selector(getter: SystemIconImage.legacyCGImage)) {
                image.legacyCGImage
            } else {
                nil
            }
            return cgImage.map { UIImage(cgImage: $0, scale: scale, orientation: .up).withRenderingMode(.alwaysOriginal) }
        }
    }
}
