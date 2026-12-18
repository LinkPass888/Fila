// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import FilaLog
import FilaProtocol
import Foundation

/// A `LocalFileAccess` decorator for the sandboxed IPA: before each operation
/// it asks the selected sandbox escape for access to the affected paths, then
/// forwards to the in-process `LocalFileService`.
public final class SandboxEscapingFileAccess: LocalFileAccess, @unchecked Sendable {
    private let inner: any LocalFileAccess

    public init(inner: any LocalFileAccess) {
        self.inner = inner
    }

    public var jobEvents: AsyncStream<JobUpdate> { inner.jobEvents }
    public var searchResults: AsyncStream<SearchUpdate> { inner.searchResults }

    public var onLinkLost: (@Sendable () -> Void)? {
        get { inner.onLinkLost }
        set { inner.onLinkLost = newValue }
    }

    public func hello() async throws -> LocalHello {
        if SandboxEscape.isEnabled {
            // Present the escape as the ordinary no-root local reach so the UI
            // uses the root "/" layout with the usual presets and trash.
            return LocalHello(protocolVersion: FilaProtocol.version, backend: .local(reach: .user))
        }
        return try await inner.hello()
    }

    public func list(directory: String, cursor: UInt64) async throws -> DirectoryPage {
        try acquire(directory, create: false)
        return try await inner.list(directory: directory, cursor: cursor)
    }

    public func closeDirectory(cursor: UInt64) async throws {
        try await inner.closeDirectory(cursor: cursor)
    }

    public func details(of path: String) async throws -> FileDetails {
        try acquire(path, create: false)
        return try await inner.details(of: path)
    }

    public func open(_ path: String, flags: Int32, mode: mode_t) async throws -> Int32 {
        if flags & O_CREAT != 0 {
            try acquire(parent(of: path), create: true)
            try acquire(path, create: true)
        } else {
            try acquire(path, create: false)
        }
        return try await inner.open(path, flags: flags, mode: mode)
    }

    public func create(_ template: NodeTemplate, at path: String, mode: mode_t?) async throws {
        try acquire(parent(of: path), create: true)
        try await inner.create(template, at: path, mode: mode)
    }

    public func rename(_ source: String, to destination: String, exclusive: Bool, overrideGuard: Bool) async throws {
        try acquire(parent(of: source), create: false)
        try acquire(parent(of: destination), create: true)
        try await inner.rename(source, to: destination, exclusive: exclusive, overrideGuard: overrideGuard)
    }

    public func remove(_ path: String, directory: Bool, overrideGuard: Bool) async throws {
        try acquire(parent(of: path), create: false)
        try await inner.remove(path, directory: directory, overrideGuard: overrideGuard)
    }

    @discardableResult
    public func setAttributes(_ change: AttributeChange, at path: String) async throws -> AttributeOutcome {
        try acquire(path, create: false)
        return try await inner.setAttributes(change, at: path)
    }

    public func replaceItem(at target: String, withTemporary temporary: String) async throws {
        try acquire(parent(of: target), create: false)
        try acquire(parent(of: temporary), create: false)
        try await inner.replaceItem(at: target, withTemporary: temporary)
    }

    public func mountPoints() async throws -> [MountPoint] {
        let mounts = try await inner.mountPoints()
        guard SandboxEscape.isEnabled else { return mounts }
        return mounts.filter { isAccessible($0.path) }
    }

    private func isAccessible(_ path: String) -> Bool {
        if canList(path) { return true }
        do {
            _ = try SandboxAccess.acquire(path: path, create: false)
        } catch {
            return false
        }
        return canList(path)
    }

    private func canList(_ path: String) -> Bool {
        guard let directory = opendir(path) else { return false }
        closedir(directory)
        return true
    }

    public func volumeInfo(for path: String) async throws -> VolumeInfo {
        try acquire(path, create: false)
        return try await inner.volumeInfo(for: path)
    }

    public func extendedAttribute(_ name: String, at path: String) async throws -> Data {
        try acquire(path, create: false)
        return try await inner.extendedAttribute(name, at: path)
    }

    public func startJob(_ job: JobRequest) async throws -> UInt64 {
        for source in job.sources { try acquire(source, create: false) }
        if let destination = job.destination { try acquire(destination, create: true) }
        return try await inner.startJob(job)
    }

    public func cancelJob(_ identifier: UInt64) async throws {
        try await inner.cancelJob(identifier)
    }

    public func fetchLog(since sequence: UInt64, level: FilaLog.Level) async throws -> (records: [FilaLog.Record], dropped: UInt64) {
        try await inner.fetchLog(since: sequence, level: level)
    }

    public func invalidate() {
        inner.invalidate()
    }

    private func parent(of path: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        return directory.isEmpty ? "/" : directory
    }

    private func acquire(_ path: String, create: Bool) throws {
        do {
            _ = try SandboxAccess.acquire(path: path, create: create)
        } catch let error as WorseQueryError {
            FilaLog.warning("sandbox escape: access to \(path) refused: \(error.localizedDescription)")
            if case .missingPath = error {
                throw FilaFailure(code: .notFound, path: path)
            }
            throw FilaFailure(code: .notPermitted, systemError: EPERM, path: path)
        } catch {
            FilaLog.error("sandbox escape: access to \(path) failed: \(error)")
            throw FilaFailure(code: .notPermitted, systemError: EPERM, path: path)
        }
    }
}
