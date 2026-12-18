// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Runtime compatibility gate for the sandbox escapes.
///
/// The escape shims are supported on iOS/iPadOS 18.0 through 27.4 Beta 1
/// (27.4.0); worse_query covers 26.0 through 27.3 Beta 1. Outside that range
/// every entry point fails closed and the sandboxed app keeps its ordinary
/// Documents-only behaviour.
public enum SandboxEscapeSupport {
    public static let minimumMajorVersion = 18
    public static let maximumMajorVersion = 27
    public static let maximumMinorVersion = 4

    public static var currentVersion: OperatingSystemVersion {
        ProcessInfo.processInfo.operatingSystemVersion
    }

    /// Whether the system version is inside the supported escape window.
    public static func isSystemSupported(_ version: OperatingSystemVersion) -> Bool {
        if version.majorVersion < minimumMajorVersion { return false }
        if version.majorVersion > maximumMajorVersion { return false }
        if version.majorVersion == maximumMajorVersion {
            return version.minorVersion <= maximumMinorVersion
        }
        return true
    }

    public static var isSystemSupported: Bool {
        isSystemSupported(currentVersion)
    }
}

/// The sandbox escape used for file access in the sandboxed IPA.
public enum SandboxEscape {
    /// True when this process is the sandboxed IPA composition, which cannot
    /// reach outside its container. The full app and the daemon are not.
    public static var isSandboxedProcess: Bool {
        LocalFileService.processReach == .container
    }

    /// Escape is active only in the sandboxed process on a supported system
    /// with a backend that can run there.
    public static var isEnabled: Bool {
        isSandboxedProcess && SandboxEscapeSupport.isSystemSupported
            && SandboxAccess.backend.isSupported(on: SandboxEscapeSupport.currentVersion)
    }
}
