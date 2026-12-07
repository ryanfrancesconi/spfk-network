# SPFKNetwork
[![Version](https://img.shields.io/github/v/tag/ryanfrancesconi/spfk-network)](https://github.com/ryanfrancesconi/spfk-network/tags)
[![Swift](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-network%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/ryanfrancesconi/spfk-network)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-network%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/ryanfrancesconi/spfk-network)

Small networking helpers built on `URLSession` and Swift concurrency.

## Features

- `NetworkIO` fetches data, sends requests, and treats a non-2xx status as an error
- `BufferedDownloader` streams a download to a file with progress events, and deletes the partial
  file if the download fails
- Without a `Content-Length`, download progress does not reach completion until the stream ends
- `OptionalDownloadStore` installs optional folders of files listed in a catalog compiled into the
  app, checking each file's size and SHA-256 and moving the folder into place only once it verifies,
  so a partial download is never visible and two apps installing at once end with one good copy

## Concurrency

Swift 6 language mode with strict concurrency checking. `BufferedDownloader` and
`OptionalDownloadStore` are actors. Cancelling the calling task, or `BufferedDownloader.cancel()`,
stops a download at its next buffer flush and deletes the partial file. An install refuses to start
while the same store is installing that item, and a cancelled install leaves no partial folder.
Progress and state callbacks are `@Sendable` and run off the main actor; hop there to update UI.

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).
