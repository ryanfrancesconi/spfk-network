// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-network

import Foundation
import os
import SPFKBase

/// Installs, verifies and removes the items of one ``OptionalDownloadCatalog`` under a root folder.
///
/// An item's folder appears at its final name only by one move, after every file has passed its
/// size and checksum, so a partial download is never visible. Nothing is deleted except by
/// ``remove(_:)`` and the install's own temporary folder.
public actor OptionalDownloadStore {
    public nonisolated let catalog: OptionalDownloadCatalog
    public nonisolated let rootURL: URL
    /// The catalog's base URL, or the development override in its place.
    public nonisolated let sourceURL: URL

    /// How old a hidden `.partial` or `.removing` folder in the root must be before an install
    /// removes it; younger ones may be another app's install in progress.
    static let leftoverAge: TimeInterval = 24 * 60 * 60

    private var active: [String: Activity] = [:]

    private final class Activity: Sendable {
        let fraction = OSAllocatedUnfairLock<UnitInterval>(initialState: 0)
        let failure = OSAllocatedUnfairLock<String?>(initialState: nil)
        let isRunning = OSAllocatedUnfairLock(initialState: true)
    }

    /// - Parameters:
    ///   - rootURL: Defaults to the catalog's ``OptionalDownloadCatalog/sharedRootURL``.
    ///   - sourceOverride: Replaces the catalog's base URL, for installing from a local folder.
    public init(catalog: OptionalDownloadCatalog, rootURL: URL? = nil, sourceOverride: URL? = nil) {
        self.catalog = catalog
        self.rootURL = rootURL ?? catalog.sharedRootURL
        sourceURL = sourceOverride ?? catalog.baseURL
    }

    public nonisolated func folderURL(for item: OptionalDownloadItem) -> URL {
        rootURL.appendingPathComponent(item.folderName, isDirectory: true)
    }

    /// Installed means every file is present at its listed size; ``verify(_:)`` reads the checksums.
    /// A folder that is there without that is damaged, whatever an earlier install reported.
    public func state(of item: OptionalDownloadItem) -> OptionalDownloadState {
        if let activity = active[item.folderName], activity.isRunning.withLock({ $0 }) {
            return .downloading(activity.fraction.withLock { $0 })
        }
        if hasExpectedSizes(item) { return .installed }
        if folderURL(for: item).exists { return .damaged }
        if let failure = active[item.folderName]?.failure.withLock({ $0 }) { return .failed(failure) }
        return .notInstalled
    }

    /// Downloads, verifies and moves the item into place, or reuses a folder already there that verifies.
    /// - Parameter failureHeadline: Shown above the error in ``OptionalDownloadState/failed(_:)``.
    /// - Returns: The item's folder.
    @discardableResult
    public func install(
        _ item: OptionalDownloadItem,
        failureHeadline: String,
        onState: (@Sendable (OptionalDownloadState) -> Void)? = nil
    ) async throws -> URL {
        if let current = active[item.folderName], current.isRunning.withLock({ $0 }) {
            throw OptionalDownloadError.installInProgress(item.folderName)
        }

        let activity = Activity()
        active[item.folderName] = activity
        onState?(.downloading(0))

        do {
            let url = try await performInstall(item, activity: activity, onState: onState)
            active[item.folderName] = nil
            onState?(.installed)
            return url
        } catch is CancellationError {
            active[item.folderName] = nil
            onState?(state(of: item))
            throw CancellationError()
        } catch {
            let message = error.message(headline: failureHeadline)
            activity.failure.withLock { $0 = message }
            activity.isRunning.withLock { $0 = false }
            onState?(.failed(message))
            throw error
        }
    }

    /// Removes the item's folder, first moving it off its name so no reader finds it half removed.
    public func remove(_ item: OptionalDownloadItem) throws {
        if let current = active[item.folderName], current.isRunning.withLock({ $0 }) {
            throw OptionalDownloadError.installInProgress(item.folderName)
        }
        active[item.folderName] = nil

        let folder = folderURL(for: item)
        guard folder.exists else { return }

        let doomed = temporaryURL(for: item, suffix: "removing")
        try FileManager.default.moveItem(at: folder, to: doomed)
        try FileManager.default.removeItem(at: doomed)
    }

    /// Reads every file of the installed item and throws on the first that is missing or differs.
    public nonisolated func verify(_ item: OptionalDownloadItem) async throws {
        try await Self.verify(item, in: folderURL(for: item))
    }

    // MARK: - Install

    private func performInstall(
        _ item: OptionalDownloadItem,
        activity: Activity,
        onState: (@Sendable (OptionalDownloadState) -> Void)?
    ) async throws -> URL {
        try item.validate()

        let folder = folderURL(for: item)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        removeLeftovers()

        if folder.exists {
            try await verifyExisting(item, at: folder)
            return folder
        }

        let temporary = temporaryURL(for: item, suffix: "partial")
        defer { try? FileManager.default.removeItem(at: temporary) }

        try await download(item, into: temporary, activity: activity, onState: onState)
        try await Self.verify(item, in: temporary)
        try Task.checkCancellation()

        if try Self.place(temporary, at: folder) {
            return folder
        }

        // Another installer placed the folder first.
        try await verifyExisting(item, at: folder)
        return folder
    }

    private func download(
        _ item: OptionalDownloadItem,
        into temporary: URL,
        activity: Activity,
        onState: (@Sendable (OptionalDownloadState) -> Void)?
    ) async throws {
        let total = Double(max(item.totalSize, 1))
        let remoteFolder = sourceURL.appendingPathComponent(item.folderName, isDirectory: true)
        var completed: Int64 = 0

        for file in item.files {
            let destination = temporary.appendingPathComponent(file.path, isDirectory: false)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )

            let done = completed
            let size = file.size

            _ = try await BufferedDownloader().download(
                name: item.name,
                from: remoteFolder.appendingPathComponent(file.path, isDirectory: false),
                to: destination
            ) { event in
                guard case let .progress(identifier) = event else { return }
                let fraction = (Double(done) + identifier.fractionCompleted * Double(size)) / total
                activity.fraction.withLock { $0 = min(fraction, 1) }
                onState?(.downloading(min(fraction, 1)))
            }

            completed += file.size
            let fraction = Double(completed) / total
            activity.fraction.withLock { $0 = fraction }
            onState?(.downloading(fraction))
        }
    }

    private func verifyExisting(_ item: OptionalDownloadItem, at folder: URL) async throws {
        do {
            try await Self.verify(item, in: folder)
        } catch let error as OptionalDownloadError {
            throw OptionalDownloadError.existingFolderFailsVerification(
                item.folderName, underlying: error.localizedDescription
            )
        }
    }

    /// Moves `temporary` to `folder` in one rename. Returns false, leaving `temporary`, when a
    /// non-empty folder is already there.
    static func place(_ temporary: URL, at folder: URL) throws -> Bool {
        guard rename(temporary.path, folder.path) == 0 else {
            let code = errno
            if code == ENOTEMPTY || code == EEXIST { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        return true
    }

    /// Removes hidden `.partial` and `.removing` folders an interrupted install or Remove left in
    /// the root, once they are ``leftoverAge`` old.
    private func removeLeftovers() {
        let fileManager = FileManager.default
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.creationDateKey])
        } catch {
            Log.error("Couldn't list \(rootURL.path):", error)
            return
        }

        let cutoff = Date(timeIntervalSinceNow: -Self.leftoverAge)

        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".partial") || name.hasSuffix(".removing") else { continue }

            do {
                guard let created = try url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      created < cutoff else { continue }
                try fileManager.removeItem(at: url)
            } catch {
                Log.error("Couldn't remove \(url.path):", error)
            }
        }
    }

    private func temporaryURL(for item: OptionalDownloadItem, suffix: String) -> URL {
        rootURL.appendingPathComponent(".\(item.folderName).\(UUID().uuidString).\(suffix)", isDirectory: true)
    }

    private func hasExpectedSizes(_ item: OptionalDownloadItem) -> Bool {
        let folder = folderURL(for: item)
        return item.files.allSatisfy { file in
            Self.size(of: folder.appendingPathComponent(file.path)) == file.size
        }
    }
}
