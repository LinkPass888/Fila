import Darwin
import FilaBackendUI
import ObjectiveC
import UIKit

/// Application artwork for the sandboxed IPA. IconServices resolves system
/// app and service icons by bundle identifier; third-party bundles live
/// under /var/containers/Bundle, which the sandbox escape cannot reach, so
/// those containers keep the generic icon instead of the system placeholder.
@MainActor
final class LocalApplicationArtwork: ApplicationArtwork {
    static let shared = LocalApplicationArtwork()

    private let icons = NSCache<NSString, UIImage>()

    var placeholder: UIImage? {
        FilePresentation.image(for: .artwork("application"))
    }

    func cachedIcon(for identifier: String?) -> UIImage? {
        guard let identifier else { return placeholder }
        return icons.object(forKey: identifier as NSString)
    }

    func icon(for identifier: String?) async -> UIImage? {
        guard let identifier, identifier.hasPrefix("com.apple.") else { return placeholder }
        if let image = icons.object(forKey: identifier as NSString) { return image }
        let scale = Self.displayScale
        let image = await Task.detached(priority: .userInitiated) {
            LocalApplicationIconRenderer.image(for: identifier, scale: scale)
        }.value
        if let image { icons.setObject(image, forKey: identifier as NSString) }
        return image ?? placeholder
    }

    private static var displayScale: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return max(scene?.traitCollection.displayScale ?? UITraitCollection.current.displayScale, 1)
    }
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

    static func image(for identifier: String, scale: CGFloat) -> UIImage? {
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
