// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-network

import Foundation

/// One file of an ``OptionalDownloadItem``, at a path relative to the item's folder.
public struct OptionalDownloadFile: Sendable, Hashable, Codable {
    /// Slash-separated, relative to the item's folder; never absolute and never containing `..`.
    public let path: String
    public let size: Int64
    /// Lowercase hexadecimal SHA-256 of the file's contents.
    public let sha256: String

    public init(path: String, size: Int64, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256.lowercased()
    }
}

/// A folder of files installed on request, verified against the sizes and checksums it lists.
public struct OptionalDownloadItem: Sendable, Hashable, Codable, Identifiable {
    public let name: String
    public let version: String
    public let files: [OptionalDownloadFile]

    public init(name: String, version: String, files: [OptionalDownloadFile]) {
        self.name = name
        self.version = version
        self.files = files
    }

    public var id: String { folderName }

    /// `<name>-<version>`: the item's folder, both on the server and on disk.
    public var folderName: String { "\(name)-\(version)" }

    public var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Throws ``OptionalDownloadError/malformedItem(_:reason:)`` for an empty or unsafe name,
    /// a path that could leave the folder, a repeated path, a non-positive size or a checksum
    /// that is not 64 hexadecimal digits.
    public func validate() throws {
        func fail(_ reason: String) -> OptionalDownloadError {
            .malformedItem(folderName, reason: reason)
        }

        for part in [name, version] {
            guard !part.isEmpty, !part.contains("/"), !part.hasPrefix(".") else {
                throw fail("name and version must be non-empty, without '/' or a leading '.'")
            }
        }

        guard !files.isEmpty else { throw fail("no files") }

        var paths = Set<String>()

        for file in files {
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)

            guard !file.path.hasPrefix("/"),
                  !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
            else { throw fail("unsafe path \(file.path)") }

            guard paths.insert(file.path).inserted else { throw fail("repeated path \(file.path)") }
            guard file.size > 0 else { throw fail("non-positive size for \(file.path)") }

            guard file.sha256.count == 64, file.sha256.allSatisfy(\.isHexDigit) else {
                throw fail("checksum of \(file.path) is not 64 hex digits")
            }
        }
    }
}

/// The items one app can install, compiled into it, and where they are served from.
public struct OptionalDownloadCatalog: Sendable, Hashable {
    /// The folder under the shared support directory that holds this catalog's items.
    public let folderName: String
    /// Item `x` is served at `<baseURL>/<x.folderName>/<file path>`.
    public let baseURL: URL
    public let items: [OptionalDownloadItem]

    public init(folderName: String, baseURL: URL, items: [OptionalDownloadItem]) {
        self.folderName = folderName
        self.baseURL = baseURL
        self.items = items
    }

    /// `~/Library/Application Support/Spongefork/<folderName>`, shared by every Spongefork app.
    public var sharedRootURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Spongefork", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    public func item(named name: String) -> OptionalDownloadItem? {
        items.first { $0.name == name }
    }

    /// Validates every item and that no two share a folder.
    public func validate() throws {
        var folders = Set<String>()

        for item in items {
            try item.validate()

            guard folders.insert(item.folderName).inserted else {
                throw OptionalDownloadError.malformedItem(item.folderName, reason: "repeated folder")
            }
        }
    }
}
