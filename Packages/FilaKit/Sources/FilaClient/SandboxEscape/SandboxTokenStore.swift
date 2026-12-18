// SPDX-License-Identifier: GPL-3.0-or-later
import CFilaEscape
import Darwin
import FilaLog
import Foundation

/// Persists and consumes sandbox-extension tokens issued by an external
/// activation helper (YangJiiii/blobswap).
///
/// The helper signs the container/library roots and returns persistent token
/// strings. Fila consumes them once on import and again on every launch; the
/// resulting process-wide extensions let file access bypass the hotd0g XPC
/// chain for the covered paths.
public enum SandboxTokenStore {
    public static let defaultsKey = "wiki.qaq.fila.sandboxEscape.tokens.v1"
    private static let lock = NSLock()
    private static var consumedRoots: Set<String> = []

    /// Root paths covered by successfully consumed tokens.
    public static var activeTokenPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return consumedRoots.sorted()
    }

    public static var savedTokenStrings: [String] {
        UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
    }

    /// Consumes any previously saved tokens on launch.
    @discardableResult
    public static func consumeSavedTokens() -> [String] {
        let saved = savedTokenStrings
        guard !saved.isEmpty else { return [] }
        var okRoots: Set<String> = []
        var consumed = 0
        for raw in saved {
            if hd_consume_token(raw) >= 0 {
                consumed += 1
                if let path = extractPath(from: raw) {
                    okRoots.insert(normalizePath(path))
                }
            }
        }
        lock.lock()
        consumedRoots.formUnion(okRoots)
        let all = consumedRoots.sorted()
        lock.unlock()
        FilaLog.info("sandbox escape: consumed \(consumed) saved token(s) covering \(all.count) path(s)")
        return all
    }

    /// Whether a token already covers this path, so it can be opened directly.
    public static func hasTokenCoverage(for path: String) -> Bool {
        let target = normalizePath(path)
        lock.lock()
        let roots = consumedRoots
        lock.unlock()
        for root in roots where target == root || target.hasPrefix(root + "/") {
            return true
        }
        return false
    }

    /// Imports one or more newline-separated token strings, consumes the valid
    /// ones immediately, and persists them.
    @discardableResult
    public static func importTokens(_ raw: String) -> (consumed: Int, paths: [String]) {
        let candidates = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var valid = savedTokenStrings
        var consumedCount = 0
        var added: [String] = []

        for token in candidates {
            guard hd_consume_token(token) >= 0 else { continue }
            consumedCount += 1
            if let path = extractPath(from: token) {
                let normalized = normalizePath(path)
                lock.lock()
                consumedRoots.insert(normalized)
                lock.unlock()
                added.append(normalized)
            }
            if !valid.contains(token) { valid.append(token) }
        }
        if consumedCount > 0 {
            UserDefaults.standard.set(valid, forKey: defaultsKey)
        }
        FilaLog.info("sandbox escape: imported \(consumedCount) token(s) covering \(added.count) path(s)")
        return (consumedCount, added)
    }

    public static func clearImportedTokens() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        lock.lock()
        consumedRoots.removeAll()
        lock.unlock()
        FilaLog.info("sandbox escape: cleared saved tokens")
    }

    // MARK: - Helpers

    /// The last `;`-separated field of a token is the path it covers.
    private static func extractPath(from token: String) -> String? {
        guard let last = token.split(separator: ";").last else { return nil }
        let path = String(last).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? path : nil
    }

    private static func normalizePath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized == "/var" {
            normalized = "/private/var"
        } else if normalized.hasPrefix("/var/") {
            normalized = "/private" + normalized
        }
        return normalized
    }
}
