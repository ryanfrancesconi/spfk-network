// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-network

import CryptoKit
import Foundation

extension OptionalDownloadStore {
    private static let readSize = 1 << 20

    static func verify(_ item: OptionalDownloadItem, in folder: URL) async throws {
        for file in item.files {
            let url = folder.appendingPathComponent(file.path, isDirectory: false)

            guard let actual = size(of: url) else {
                throw OptionalDownloadError.missingFile(file.path)
            }
            guard actual == file.size else {
                throw OptionalDownloadError.sizeMismatch(file.path, expected: file.size, actual: actual)
            }
            guard try sha256(of: url) == file.sha256 else {
                throw OptionalDownloadError.checksumMismatch(file.path)
            }
        }
    }

    /// Lowercase hexadecimal SHA-256 of the file, read in 1 MiB pieces.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()

        while true {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: readSize), !data.isEmpty else { break }
            hasher.update(data: data)
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The size of a regular file, or nil when there is none.
    static func size(of url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize
        else { return nil }
        return Int64(size)
    }
}
