import Foundation

/// YouTube songs as files: the ones played last stay in the cache, so that going back to one needs no network.
public actor SongStore {
  /// About five hours at the quality YouTube gives.
  static let mostPerSong = 300 << 20

  private struct Download {
    let task: Task<URL, any Error>
    /// The player and the one fetching ahead can want the same song.
    var waiting: Set<UUID> = []
  }

  private let folder: URL
  private let mostSongs: Int
  private let mostBytes: Int
  private let fetch: @Sendable (String, URL) async throws -> URL
  private var downloads: [String: Download] = [:]
  private var isTidied = false

  public init(profile: Profile, catalogue: Catalogue) {
    self.init(folder: profile.cache.appending(path: "youtube", directoryHint: .isDirectory)) {
      try await catalogue.download($0, into: $1)
    }
  }

  init(
    folder: URL, mostSongs: Int = 40, mostBytes: Int = 1 << 30,
    fetch: @escaping @Sendable (String, URL) async throws -> URL
  ) {
    self.folder = folder
    self.mostSongs = mostSongs
    self.mostBytes = mostBytes
    self.fetch = fetch
  }

  /// Nil when it has to be fetched first.
  public nonisolated func cached(_ video: String) -> URL? {
    let file = file(of: video)
    return FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
  }

  /// The song as a file, fetched if need be. A download nobody waits for any more is stopped.
  public func song(_ video: String) async throws -> URL {
    tidy()
    if let file = cached(video) {
      touch(file)
      return file
    }
    let download = downloads[video] ?? start(video), waiter = UUID()
    downloads[video] = download
    downloads[video]?.waiting.insert(waiter)
    defer { leave(video, download.task, waiter) }
    return try await withTaskCancellationHandler {
      let file = try await download.task.value
      try Task.checkCancellation()
      return file
    } onCancel: {
      Task { await self.leave(video, download.task, waiter) }
    }
  }

  private func start(_ video: String) -> Download {
    Download(
      task: Task {
        // A folder to itself: the helper empties the one it is given.
        let partial = self.partial.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: partial) }
        let fetched = try await fetch(video, partial)
        try Task.checkCancellation()
        let file = file(of: video)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: fetched)
        touch(file)
        trim(keeping: file)
        return file
      })
  }

  /// The last one to leave stops the download, if it is not done. It is forgotten at once, so that whoever comes back
  /// for the song starts another rather than waiting for one that was stopped.
  private func leave(_ video: String, _ task: Task<URL, any Error>, _ waiter: UUID) {
    guard downloads[video]?.task == task, downloads[video]?.waiting.remove(waiter) != nil,
      downloads[video]?.waiting.isEmpty == true
    else { return }
    task.cancel()
    downloads[video] = nil
  }

  // MARK: Files

  private nonisolated var partial: URL { folder.appending(path: "partial", directoryHint: .isDirectory) }

  /// Anything else in a name could lead out of the folder.
  private nonisolated func file(of video: String) -> URL {
    folder.appending(path: video.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } + ".m4a")
  }

  /// Files are dated by their last use, which is what decides which ones go.
  private func touch(_ file: URL) {
    try? FileManager.default.setAttributes(
      [.modificationDate: Date.now], ofItemAtPath: file.path(percentEncoded: false))
  }

  /// What a run that was cut short left behind.
  private func tidy() {
    guard !isTidied else { return }
    isTidied = true
    if downloads.isEmpty { try? FileManager.default.removeItem(at: partial) }
  }

  private func trim(keeping newest: URL) {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
    let songs = files.compactMap { file -> (file: URL, date: Date, size: Int)? in
      guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
      return (file, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
    }.sorted { $0.date > $1.date }
    var bytes = 0
    for (index, song) in songs.enumerated() {
      bytes += song.size
      // The newest two are what plays and what follows it, whatever their size.
      if index >= 2, index >= mostSongs || bytes > mostBytes { try? FileManager.default.removeItem(at: song.file) }
    }
  }
}
