// Copyright Ryan Francesconi. All Rights Reserved.

import CryptoKit
import Foundation
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKNetwork

final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [OptionalDownloadState] = []

    func append(_ state: OptionalDownloadState) {
        lock.withLock { storage.append(state) }
    }

    var states: [OptionalDownloadState] { lock.withLock { storage } }
}

@Suite(.tags(.file))
final class OptionalDownloadStoreTests: BinTestCase {
    private let headline = "Couldn't download test item"

    private var source: URL { bin.appendingPathComponent("source", isDirectory: true) }
    private var root: URL { bin.appendingPathComponent("root", isDirectory: true) }

    /// Writes the files into the source folder and returns an item whose entries describe `listed`.
    private func makeItem(
        _ contents: [String: Data],
        listed: [String: Data]? = nil,
        name: String = "thing"
    ) throws -> OptionalDownloadItem {
        let item = OptionalDownloadItem(
            name: name,
            version: "1",
            files: (listed ?? contents).sorted { $0.key < $1.key }.map { path, data in
                OptionalDownloadFile(
                    path: path,
                    size: Int64(data.count),
                    sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                )
            }
        )

        for (path, data) in contents {
            let url = source.appendingPathComponent(item.folderName).appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url)
        }
        return item
    }

    private func makeStore(_ item: OptionalDownloadItem) throws -> OptionalDownloadStore {
        let unused = try #require(URL(string: "https://optional-download.invalid/"))
        let catalog = OptionalDownloadCatalog(folderName: "Things", baseURL: unused, items: [item])
        return OptionalDownloadStore(catalog: catalog, rootURL: root, sourceOverride: source)
    }

    private var sample: [String: Data] {
        [
            "a.bin": Data(repeating: 0xA1, count: 200_000),
            "Data/nested/b.json": Data("{\"b\": 1}".utf8),
        ]
    }

    private func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".") }
    }

    // MARK: - Install

    @Test func installPlacesVerifiedFolderAndReportsStates() async throws {
        let item = try makeItem(sample)
        let store = try makeStore(item)
        let log = StateLog()

        #expect(await store.state(of: item) == .notInstalled)

        let folder = try await store.install(item, failureHeadline: headline) { log.append($0) }

        #expect(folder == root.appendingPathComponent("thing-1"))
        #expect(try Data(contentsOf: folder.appendingPathComponent("Data/nested/b.json")) == sample["Data/nested/b.json"])
        #expect(await store.state(of: item) == .installed)
        try await store.verify(item)
        #expect(try leftovers().isEmpty)

        let states = log.states
        #expect(states.first == .downloading(0))
        #expect(states.last == .installed)

        let fractions = states.compactMap { state -> Double? in
            if case let .downloading(fraction) = state { return fraction }
            return nil
        }
        #expect(fractions.count > 2)
        #expect(fractions.last == 1)
        #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func wrongChecksumFailsAndLeavesNothing() async throws {
        let actual = Data(repeating: 0x01, count: 64)
        let listed = Data(repeating: 0x02, count: 64)
        let item = try makeItem(["a.bin": actual], listed: ["a.bin": listed])
        let store = try makeStore(item)
        let log = StateLog()

        let headline = self.headline
        await #expect(throws: OptionalDownloadError.checksumMismatch("a.bin")) {
            try await store.install(item, failureHeadline: headline) { log.append($0) }
        }

        #expect(!store.folderURL(for: item).exists)
        #expect(try leftovers().isEmpty)

        guard case let .failed(message) = await store.state(of: item) else {
            Issue.record("expected a failed state")
            return
        }
        #expect(message.hasPrefix(headline + "\n"))
        #expect(log.states.last == .failed(message))
    }

    @Test func truncatedFileFails() async throws {
        let full = Data(repeating: 0x03, count: 1_000)
        let item = try makeItem(["a.bin": full.prefix(600)], listed: ["a.bin": full])
        let store = try makeStore(item)

        let headline = self.headline
        await #expect(throws: OptionalDownloadError.sizeMismatch("a.bin", expected: 1_000, actual: 600)) {
            try await store.install(item, failureHeadline: headline)
        }
        #expect(!store.folderURL(for: item).exists)
        #expect(try leftovers().isEmpty)
    }

    @Test func failedInstallRestartsFromScratch() async throws {
        let good = Data(repeating: 0x04, count: 500)
        let item = try makeItem(["a.bin": good.prefix(10)], listed: ["a.bin": good])
        let store = try makeStore(item)

        let headline = self.headline
        await #expect(throws: OptionalDownloadError.self) {
            try await store.install(item, failureHeadline: headline)
        }

        try good.write(to: source.appendingPathComponent("thing-1/a.bin"))
        try await store.install(item, failureHeadline: headline)

        #expect(await store.state(of: item) == .installed)
    }

    @Test func concurrentInstallsEndWithOneGoodCopy() async throws {
        let item = try makeItem(sample)
        let first = try makeStore(item)
        let second = try makeStore(item)
        let headline = self.headline

        async let a = first.install(item, failureHeadline: headline)
        async let b = second.install(item, failureHeadline: headline)
        let (urlA, urlB) = try await (a, b)

        #expect(urlA == urlB)
        try await first.verify(item)
        #expect(try leftovers().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["thing-1"])
    }

    /// The losing side of two installers renaming into one folder keeps its copy for the caller to discard.
    @Test func placeRefusesAnOccupiedFolder() throws {
        let occupied = bin.appendingPathComponent("occupied", isDirectory: true)
        let incoming = bin.appendingPathComponent("incoming", isDirectory: true)
        try occupied.createDirectory()
        try incoming.createDirectory()
        try Data("x".utf8).write(to: occupied.appendingPathComponent("x"))
        try Data("y".utf8).write(to: incoming.appendingPathComponent("y"))

        #expect(try OptionalDownloadStore.place(incoming, at: occupied) == false)
        #expect(incoming.appendingPathComponent("y").exists)
        #expect(occupied.appendingPathComponent("x").exists)
    }

    // MARK: - Existing folders

    @Test func existingVerifiedFolderIsReusedWithoutDownloading() async throws {
        let item = try makeItem(sample)
        let store = try makeStore(item)
        try await store.install(item, failureHeadline: headline)

        try FileManager.default.removeItem(at: source)
        try await store.install(item, failureHeadline: headline)

        #expect(await store.state(of: item) == .installed)
    }

    @Test func existingFolderThatFailsVerificationIsKept() async throws {
        let item = try makeItem(sample)
        let store = try makeStore(item)
        try await store.install(item, failureHeadline: headline)

        let damaged = store.folderURL(for: item).appendingPathComponent("a.bin")
        try Data(repeating: 0xEE, count: 200_000).write(to: damaged)

        let headline = self.headline
        let error = await #expect(throws: OptionalDownloadError.self) {
            try await store.install(item, failureHeadline: headline)
        }
        guard case .existingFolderFailsVerification = error else {
            Issue.record("expected existingFolderFailsVerification, got \(String(describing: error))")
            return
        }
        #expect(try Data(contentsOf: damaged) == Data(repeating: 0xEE, count: 200_000))
    }

    // MARK: - Remove

    @Test func removeDeletesTheFolderOnly() async throws {
        let item = try makeItem(sample)
        let other = try makeItem(sample, name: "other")
        let store = try makeStore(item)
        try await store.install(item, failureHeadline: headline)
        try await store.install(other, failureHeadline: headline)

        try await store.remove(item)

        #expect(await store.state(of: item) == .notInstalled)
        #expect(await store.state(of: other) == .installed)
        #expect(try leftovers().isEmpty)

        try await store.remove(item)
    }

    /// A folder missing a file is damaged until Remove deletes it.
    @Test func aFolderMissingAFileIsDamagedUntilRemoved() async throws {
        let item = try makeItem(sample)
        let store = try makeStore(item)
        try await store.install(item, failureHeadline: headline)
        try store.folderURL(for: item).appendingPathComponent("a.bin").delete()

        #expect(await store.state(of: item) == .damaged)

        try await store.remove(item)
        #expect(await store.state(of: item) == .notInstalled)
    }

    @Test func aShortFileIsDamaged() async throws {
        let item = try makeItem(sample)
        let store = try makeStore(item)
        try await store.install(item, failureHeadline: headline)
        try Data(repeating: 0xA1, count: 10).write(to: store.folderURL(for: item).appendingPathComponent("a.bin"))

        #expect(await store.state(of: item) == .damaged)
    }

    // MARK: - Leftovers

    /// A hidden entry in the root, created `age` ago.
    @discardableResult
    private func makeLeftover(_ name: String, age: TimeInterval) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url.appendingPathComponent("a.bin"))
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        return url
    }

    @Test func anInstallSweepsOnlyOldPartialAndRemovingFolders() async throws {
        let item = try makeItem(sample)
        let store = try makeStore(item)
        let day = OptionalDownloadStore.leftoverAge

        try makeLeftover(".thing-1.OLD.partial", age: day + 3_600)
        try makeLeftover(".other-2.OLD.removing", age: day + 3_600)
        try makeLeftover(".thing-1.NEW.partial", age: 60)
        try makeLeftover(".notes.OLD", age: day + 3_600)

        try await store.install(item, failureHeadline: headline)

        #expect(try Set(leftovers()) == [".thing-1.NEW.partial", ".notes.OLD"])
    }

    // MARK: - Validation

    @Test(arguments: ["../escape", "/absolute", "a//b", "./a"])
    func unsafePathsAreRejected(path: String) async throws {
        let item = OptionalDownloadItem(
            name: "thing", version: "1",
            files: [OptionalDownloadFile(path: path, size: 1, sha256: String(repeating: "a", count: 64))]
        )
        #expect(throws: OptionalDownloadError.self) { try item.validate() }

        let store = try makeStore(item)
        let headline = self.headline
        await #expect(throws: OptionalDownloadError.self) {
            try await store.install(item, failureHeadline: headline)
        }
        #expect(!root.appendingPathComponent("escape").exists)
    }

    @Test func checksumIsNormalizedAndValidated() throws {
        let file = OptionalDownloadFile(path: "a", size: 1, sha256: String(repeating: "AB", count: 32))
        #expect(file.sha256 == String(repeating: "ab", count: 32))

        let short = OptionalDownloadItem(
            name: "thing", version: "1", files: [OptionalDownloadFile(path: "a", size: 1, sha256: "abc")]
        )
        #expect(throws: OptionalDownloadError.self) { try short.validate() }
    }

    @Test func sharedRootIsUnderSpongeforkSupport() throws {
        let unused = try #require(URL(string: "https://optional-download.invalid/"))
        let catalog = OptionalDownloadCatalog(folderName: "Things", baseURL: unused, items: [])
        #expect(catalog.sharedRootURL.path.hasSuffix("Library/Application Support/Spongefork/Things"))
    }
}
