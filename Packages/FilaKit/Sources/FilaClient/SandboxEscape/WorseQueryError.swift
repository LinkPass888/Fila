// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Errors reported by the sandbox escape backends.
///
/// Kept free of localized catalogue strings because FilaClient has no
/// catalogue of its own; the decorator turns these into `FilaFailure` values
/// and the app presents those.
public enum WorseQueryError: Error, LocalizedError, Sendable {
    case invalidPath
    case missingPath
    case resolveFailed
    case createFailed
    case outsideSandbox
    case kernelRejected
    case missingAppGroup
    case cacheUnavailable
    case queryFailed(Int64)
    case hotd0gFailed(String)
    case unsupportedSystem

    public var errorDescription: String? {
        switch self {
        case .invalidPath: "The target path is not absolute."
        case .missingPath: "The target path does not exist."
        case .resolveFailed: "Unable to load containermanager."
        case .createFailed: "Unable to create the container query."
        case .outsideSandbox: "The container query returned no target."
        case .kernelRejected: "The system rejected the sandbox extension."
        case .missingAppGroup: "No usable App Group was found in the app signature."
        case .cacheUnavailable: "Unable to prepare the App Group cache."
        case let .queryFailed(code): "worse_query failed (\(code))."
        case let .hotd0gFailed(detail): "hotd0g could not grant access: \(detail)"
        case .unsupportedSystem: "The selected sandbox escape is not supported on this system."
        }
    }

    public static func from(_ code: Int64) -> Self {
        switch code {
        case -255: .missingPath
        case -1: .missingAppGroup
        case -2: .resolveFailed
        case -3: .createFailed
        case -4: .cacheUnavailable
        case -5: .outsideSandbox
        case -6: .kernelRejected
        default: .queryFailed(code)
        }
    }
}
