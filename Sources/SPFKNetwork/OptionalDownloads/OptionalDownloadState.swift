// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-network

import Foundation
import SPFKBase

public enum OptionalDownloadState: Sendable, Hashable {
    case notInstalled
    case downloading(UnitInterval)
    case installed
    /// The item's folder is there, no install is running, and a file is missing or the wrong size.
    case damaged
    /// The error, worded by `error.message(headline:)` under the caller's headline.
    case failed(String)
}

public enum OptionalDownloadError: Error, LocalizedError, Sendable, Equatable {
    case malformedItem(String, reason: String)
    case installInProgress(String)
    case missingFile(String)
    case sizeMismatch(String, expected: Int64, actual: Int64)
    case checksumMismatch(String)
    /// A folder already sits at the item's name and does not verify. Nothing deletes it but ``OptionalDownloadStore/remove(_:)``.
    case existingFolderFailsVerification(String, underlying: String)

    public var errorDescription: String? {
        switch self {
        case let .malformedItem(folder, reason):
            "\(folder) is malformed: \(reason)"
        case let .installInProgress(folder):
            "\(folder) is already being installed"
        case let .missingFile(path):
            "\(path) is missing"
        case let .sizeMismatch(path, expected, actual):
            "\(path) is \(actual) bytes, expected \(expected)"
        case let .checksumMismatch(path):
            "\(path) does not match its checksum"
        case let .existingFolderFailsVerification(folder, underlying):
            "The installed \(folder) is damaged (\(underlying)). Remove it and try again."
        }
    }
}
