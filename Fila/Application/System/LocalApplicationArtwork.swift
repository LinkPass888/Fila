import Darwin
import FilaBackendUI
import FilaClient
import FilaLog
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
        var image = await render.value
        if image == nil, let bundlePath = await LocalApplicationCatalog.shared.bundlePath(for: identifier) {
            image = await Task.detached(priority: .userInitiated) {
                LocalApplicationIconRenderer.bundleImage(at: bundlePath, scale: scale)
            }.value
        }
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

@objc private protocol ApplicationProxyClass {
    static func applicationProxyForIdentifier(_ identifier: String) -> NSObject?
}

@objc private protocol ApplicationProxyIcon {
    @objc(iconDataForVariant:withOptions:)
    func iconData(variant: Int32, options: UInt64) -> Data?
    @objc(primaryIconDataForVariant:withOptions:)
    func primaryIconData(variant: Int32, options: UInt64) -> Data?
    @objc(iconDataForVariant:)
    func iconData(variant: Int32) -> Data?
    @objc(primaryIconDataForVariant:)
    func primaryIconData(variant: Int32) -> Data?
    @objc(applicationIconImageForFormat:scale:)
    func iconImage(format: Int32, scale: CGFloat) -> UIImage?
    @objc(applicationIconImageForFormat:)
    func iconImage(format: Int32) -> UIImage?
    var iconsOfAllSizes: NSDictionary? { get }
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

@objc private protocol BundleIcon {
    init?(bundleURL: URL)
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
    private static var loggedFailures: Set<String> = []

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
            guard components.count > 2 else {
                if loggedFailures.insert(identifier).inserted {
                    FilaLog.warning("icon: no route produced an icon for \(identifier)")
                }
                return nil
            }
            candidate = components.dropLast().joined(separator: ".")
        }
    }

    // iOS 26's icon services answer disallowed clients with the same gray
    // placeholder bitmap for every third-party app, at several sizes, so
    // exact PNG comparison misses it. Fingerprint a downsampled copy of
    // the placeholder each path returns for an identifier that cannot
    // exist and compare approximately, as WQManager does.
    private static func isPlaceholder(_ image: UIImage, scale: CGFloat) -> Bool {
        if placeholderFingerprints[scale] == nil {
            let unknown = "wiki.qaq.fila.no-such-application"
            var probes: [UIImage?] = [proxyIcon(unknown, scale: scale, checkPlaceholder: false), render(unknown, scale: scale)]
            for format: Int32 in [10, 8, 2, 0, 1] {
                probes.append(privateIcon(unknown, format: format, scale: scale))
            }
            placeholderFingerprints[scale] = Set(probes.compactMap { $0.flatMap(fingerprint) })
        }
        guard let candidate = fingerprint(image) else { return false }
        return placeholderFingerprints[scale]?.contains { known in
            guard known.count == candidate.count else { return false }
            var difference = 0
            for index in known.indices {
                difference += abs(Int(known[index]) - Int(candidate[index]))
            }
            return difference / known.count < 8
        } == true
    }

    private static func fingerprint(_ image: UIImage) -> Data? {
        sample(image, side: 12)
    }

    private static func sample(_ image: UIImage, side: Int) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Data(pixels)
    }

    private static func isUsable(_ image: UIImage) -> Bool {
        guard image.cgImage != nil, image.size.width >= 24, image.size.height >= 24 else { return false }
        let ratio = image.size.width / max(image.size.height, 1)
        guard ratio >= 0.85, ratio <= 1.18, let pixels = sample(image, side: 16) else { return false }
        var minimum = Int.max
        var maximum = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luma = Int(pixels[index]) * 3 + Int(pixels[index + 1]) * 6 + Int(pixels[index + 2])
            minimum = min(minimum, luma)
            maximum = max(maximum, luma)
        }
        return maximum - minimum > 24
    }

    private static func acceptable(_ image: UIImage?, scale: CGFloat, checkPlaceholder: Bool) -> UIImage? {
        guard let image, isUsable(image) else { return nil }
        if checkPlaceholder, isPlaceholder(image, scale: scale) { return nil }
        return image.withRenderingMode(.alwaysOriginal)
    }

    // ISIcon renders from the app bundle itself, which the sandbox cannot
    // read for user apps under /var/containers, so it returns the generic
    // placeholder for everything but system apps. LSApplicationProxy is
    // served by LaunchServices and resolves user apps too (the route
    // WQManager takes first); UIKit's private lookup and ISIcon stay as
    // fallbacks for identifiers the proxy does not know.
    private static func renderCandidate(_ identifier: String, scale: CGFloat) -> UIImage? {
        if let image = proxyIcon(identifier, scale: scale, checkPlaceholder: true) {
            return image
        }
        if let image = springBoardIcon(identifier),
           let accepted = acceptable(image, scale: scale, checkPlaceholder: true)
        {
            return accepted
        }
        for format: Int32 in [10, 8, 2, 0, 1] {
            if let image = acceptable(privateIcon(identifier, format: format, scale: scale), scale: scale, checkPlaceholder: true) {
                return image
            }
        }
        if let image = bundleIcon(identifier, scale: scale),
           let accepted = acceptable(image, scale: scale, checkPlaceholder: true)
        {
            return accepted
        }
        return render(identifier, scale: scale)
    }

    // Last route that can still produce a real icon: read the app bundle
    // itself. The proxy knows where it lives, and with the sandbox escape
    // active the bundle is readable, so ISBundleIcon (which handles
    // Assets.car) and loose icon files both work.
    static func bundleImage(at bundlePath: String, scale: CGFloat) -> UIImage? {
        lock.lock()
        defer { lock.unlock() }
        guard let image = bundleIcon(at: URL(fileURLWithPath: bundlePath), scale: scale)
        else { return nil }
        return acceptable(image, scale: scale, checkPlaceholder: true)
    }

    private static func bundleIcon(_ identifier: String, scale: CGFloat) -> UIImage? {
        guard proxyAvailable,
              let proxyClass = NSClassFromString("LSApplicationProxy"),
              let proxy = unsafeBitCast(proxyClass, to: ApplicationProxyClass.Type.self)
              .applicationProxyForIdentifier(identifier)
        else { return nil }
        var bundleURL: URL?
        if proxy.responds(to: NSSelectorFromString("bundleURL")) {
            bundleURL = proxy.value(forKey: "bundleURL") as? URL
        }
        if bundleURL == nil, proxy.responds(to: NSSelectorFromString("bundlePath")),
           let path = proxy.value(forKey: "bundlePath") as? String
        {
            bundleURL = URL(fileURLWithPath: path)
        }
        guard let bundleURL else { return nil }
        return bundleIcon(at: bundleURL, scale: scale)
    }

    private static func bundleIcon(at bundleURL: URL, scale: CGFloat) -> UIImage? {
        // Grants are lazy per path and the bundle lives outside the
        // container roots file operations already granted, so ask for
        // this bundle explicitly before reading it.
        _ = try? SandboxAccess.acquire(path: bundleURL.path, create: false)
        if isAvailable,
           let iconClass = NSClassFromString("ISBundleIcon"),
           let descriptorClass = NSClassFromString("ISImageDescriptor"),
           let icon = unsafeBitCast(iconClass, to: BundleIcon.Type.self).init(bundleURL: bundleURL),
           let descriptor = unsafeBitCast(descriptorClass, to: SystemIconDescriptor.Type.self)
           .init(size: CGSize(width: 60, height: 60), scale: scale)
        {
            descriptor.shouldApplyMask = true
            if let rendered = icon.prepareImage(forDescriptor: descriptor) {
                let image = unsafeBitCast(rendered, to: SystemIconImage.self)
                let cgImage: CGImage? = if rendered.responds(to: #selector(getter: SystemIconImage.cgImage)) {
                    image.cgImage
                } else if rendered.responds(to: #selector(getter: SystemIconImage.legacyCGImage)) {
                    image.legacyCGImage
                } else {
                    nil
                }
                if let cgImage {
                    return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
                }
            }
        }
        return looseIconFile(in: bundleURL)
    }

    private static func looseIconFile(in bundleURL: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: bundleURL.appendingPathComponent("Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        var names: [String] = []
        if let icons = plist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String]
        {
            names += files
        }
        if let files = plist["CFBundleIconFiles"] as? [String] { names += files }
        if let name = plist["CFBundleIconFile"] as? String { names.append(name) }
        var best: (size: Int, image: UIImage)?
        for name in names {
            for suffix in ["@3x", "@2x", ""] {
                let file = name.hasSuffix(".png") ? name : name + suffix + ".png"
                let url = bundleURL.appendingPathComponent(file)
                guard let data = try? Data(contentsOf: url), let image = UIImage(data: data)
                else { continue }
                if best == nil || data.count > best!.size { best = (data.count, image) }
            }
        }
        return best?.image
    }

    private typealias SpringBoardIconFunction = @convention(c) (CFString) -> Unmanaged<CFData>?

    private static let springBoardIconFunction: SpringBoardIconFunction? = {
        guard let handle = dlopen(
            "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",
            RTLD_NOW,
        ), let symbol = dlsym(handle, "SBSCopyIconImagePNGDataForDisplayIdentifier")
        else { return nil }
        return unsafeBitCast(symbol, to: SpringBoardIconFunction.self)
    }()

    private static func springBoardIcon(_ identifier: String) -> UIImage? {
        guard let data = springBoardIconFunction?(identifier as CFString)?.takeRetainedValue() as Data?
        else { return nil }
        return UIImage(data: data)
    }

    private static let proxyAvailable: Bool = {
        dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_NOW) != nil
            || dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW) != nil
    }()

    private static func proxyIcon(_ identifier: String, scale: CGFloat, checkPlaceholder: Bool) -> UIImage? {
        guard proxyAvailable,
              let proxyClass = NSClassFromString("LSApplicationProxy"),
              let proxy = unsafeBitCast(proxyClass, to: ApplicationProxyClass.Type.self)
              .applicationProxyForIdentifier(identifier)
        else { return nil }
        let icon = unsafeBitCast(proxy, to: ApplicationProxyIcon.self)
        // The rendered bitmap at the start of the proxy's icon data is the
        // finished icon; the image-returning calls below it answer with
        // the generic placeholder for third-party apps in the sandbox.
        for variant: Int32 in [8, 0, 2, 10] {
            for data in iconDataValues(icon, proxy: proxy, variant: variant) {
                if let image = renderedImage(from: data),
                   image.size.width == image.size.height, image.size.width >= 256,
                   !checkPlaceholder || !isPlaceholder(image, scale: scale)
                {
                    return image.withRenderingMode(.alwaysOriginal)
                }
            }
        }
        for variant: Int32 in [10, 2, 0, 1, 8] {
            for data in iconDataValues(icon, proxy: proxy, variant: variant) {
                if let accepted = acceptable(UIImage(data: data), scale: scale, checkPlaceholder: checkPlaceholder) {
                    return accepted
                }
            }
        }
        if proxy.responds(to: #selector(getter: ApplicationProxyIcon.iconsOfAllSizes)),
           let sizes = icon.iconsOfAllSizes
        {
            let largest = sizes.allValues
                .compactMap { $0 as? Data }
                .max { $0.count < $1.count }
            if let largest,
               let accepted = acceptable(UIImage(data: largest, scale: scale), scale: scale, checkPlaceholder: checkPlaceholder)
            {
                return accepted
            }
        }
        for format: Int32 in [10, 8, 2, 0, 1] {
            if proxy.responds(to: #selector(ApplicationProxyIcon.iconImage(format:scale:))),
               let accepted = acceptable(icon.iconImage(format: format, scale: scale), scale: scale, checkPlaceholder: checkPlaceholder)
            {
                return accepted
            }
            if proxy.responds(to: #selector(ApplicationProxyIcon.iconImage(format:))),
               let accepted = acceptable(icon.iconImage(format: format), scale: scale, checkPlaceholder: checkPlaceholder)
            {
                return accepted
            }
        }
        return nil
    }

    private static func iconDataValues(
        _ icon: ApplicationProxyIcon, proxy: NSObject, variant: Int32,
    ) -> [Data] {
        var values: [Data] = []
        if proxy.responds(to: #selector(ApplicationProxyIcon.iconData(variant:options:))),
           let data = icon.iconData(variant: variant, options: 0)
        {
            values.append(data)
        }
        if proxy.responds(to: #selector(ApplicationProxyIcon.primaryIconData(variant:options:))),
           let data = icon.primaryIconData(variant: variant, options: 0)
        {
            values.append(data)
        }
        if proxy.responds(to: #selector(ApplicationProxyIcon.iconData(variant:))),
           let data = icon.iconData(variant: variant)
        {
            values.append(data)
        }
        if proxy.responds(to: #selector(ApplicationProxyIcon.primaryIconData(variant:))),
           let data = icon.primaryIconData(variant: variant)
        {
            values.append(data)
        }
        return values
    }

    // The proxy's icon data starts with a 48-byte header (version, pixel
    // byte count, then width and height as floats) followed by the raw
    // rendered pixels, 4 or 8 bytes per pixel.
    private static func renderedImage(from data: Data) -> UIImage? {
        let headerBytes = 48
        guard data.count >= headerBytes else { return nil }
        func uint32(at offset: Int) -> UInt32 {
            data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        }
        func float(at offset: Int) -> Float {
            data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
        }
        let version = uint32(at: 0)
        let pixelBytes = Int(uint32(at: 4))
        let width = float(at: 16)
        let height = float(at: 20)
        guard version == 9, pixelBytes > 0,
              width >= 1, height >= 1, width <= 4096, height <= 4096,
              width == width.rounded(), height == height.rounded(),
              pixelBytes <= data.count - headerBytes
        else { return nil }
        let w = Int(width)
        let h = Int(height)
        let bytesPerPixel = pixelBytes / (w * h)
        guard bytesPerPixel * w * h == pixelBytes, bytesPerPixel == 8 || bytesPerPixel == 4
        else { return nil }
        let pixels = data.subdata(in: headerBytes ..< headerBytes + pixelBytes)
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let wide = bytesPerPixel == 8
        guard let space = CGColorSpace(name: wide ? CGColorSpace.extendedSRGB : CGColorSpace.sRGB)
        else { return nil }
        let info: CGBitmapInfo = wide
            ? [.byteOrder16Little, .floatComponents, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
            : [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)]
        guard let cgImage = CGImage(
            width: w, height: h, bitsPerComponent: wide ? 16 : 8,
            bitsPerPixel: bytesPerPixel * 8, bytesPerRow: w * bytesPerPixel,
            space: space, bitmapInfo: info, provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent,
        ) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private static func privateIcon(_ identifier: String, format: Int32, scale: CGFloat) -> UIImage? {
        let selector = NSSelectorFromString("_applicationIconImageForBundleIdentifier:format:scale:")
        guard UIImage.responds(to: selector) else { return nil }
        return unsafeBitCast(UIImage.self, to: PrivateApplicationIcon.Type.self)
            ._applicationIconImageForBundleIdentifier(identifier, format: format, scale: scale)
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
