import Foundation

/// How one song can be had.
struct SongSource: Sendable {
  /// In seconds, as the source says.
  var length: Double?
  /// Piece by piece. The number is how many addresses in a row were no good.
  var address: @Sendable (Int) async throws -> StreamAddress
  /// Whole, into an empty folder, when that does not work. `isReadable` is false when it came but macOS cannot decode it.
  var fetch: @Sendable (_ folder: URL, _ isReadable: Bool) async throws -> URL
}

/// Songs from the internet: played while they come down, and the ones played last stay in the cache as files, so that
/// going back to one needs no network.
public actor SongStore {
  /// For a song that cannot be streamed. About five hours at the quality YouTube gives.
  static let mostPerSong = 300 << 20

  public typealias Source = AudioEngine.Song.Source

  /// A song on its way to being playable.
  private struct Opening {
    let task: Task<Source, any Error>
    /// The player and the one fetching ahead can want the same song.
    var waiting: Set<UUID> = []
  }

  private let folder: URL
  private let mostSongs: Int
  private let mostBytes: Int
  private let session: URLSession
  /// For a song that is asked for by its name alone: a video of YouTube's.
  private let usual: @Sendable (String) -> SongSource
  private var openings: [String: Opening] = [:]
  /// The ones that play or are about to. Who plays them keeps them, not this.
  private var streams: [String: Weak] = [:]
  private var isTidied = false

  private struct Weak { weak var stream: SongStream? }

  public init(profile: Profile, catalogue: Catalogue, network: NetworkSettings = .system) {
    let configuration = network.sessionConfiguration()
    // The songs are the cache.
    configuration.urlCache = nil
    self.init(
      folder: profile.cache.appending(path: "youtube", directoryHint: .isDirectory),
      session: URLSession(configuration: configuration),
      address: { try await catalogue.address(of: $0, refusals: $1) },
      fetch: { try await catalogue.download($0, into: $1) })
  }

  init(
    folder: URL, mostSongs: Int = 40, mostBytes: Int = 1 << 30, session: URLSession = .shared,
    address: @escaping @Sendable (String, Int) async throws -> StreamAddress = { _, _ in throw StreamError.notStreamable },
    fetch: @escaping @Sendable (String, URL) async throws -> URL
  ) {
    self.folder = folder
    self.mostSongs = mostSongs
    self.mostBytes = mostBytes
    self.session = session
    usual = { song in SongSource(address: { try await address(song, $0) }, fetch: { folder, _ in try await fetch(song, folder) }) }
  }

  /// Nil when it has to be fetched first.
  public nonisolated func cached(_ video: String) -> URL? {
    let file = file(of: video)
    return FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
  }

  /// The song, ready to be played: as a file if it is there, and otherwise as a stream that has begun. What nobody
  /// waits for any more is stopped.
  public func song(_ video: String) async throws -> Source { try await song(video, from: usual(video)) }

  func song(_ video: String, from source: SongSource) async throws -> Source {
    tidy()
    if let file = cached(video) {
      touch(file)
      return .file(file)
    }
    if let stream = streams[video]?.stream, stream.error == nil { return .stream(stream) }
    let opening = openings[video] ?? open(video, source), waiter = UUID()
    openings[video] = opening
    openings[video]?.waiting.insert(waiter)
    defer { leave(video, opening.task, waiter) }
    return try await withTaskCancellationHandler {
      let source = try await opening.task.value
      try Task.checkCancellation()
      return source
    } onCancel: {
      Task { await self.leave(video, opening.task, waiter) }
    }
  }

  private func open(_ video: String, _ source: SongSource) -> Opening {
    Opening(
      task: Task {
        do { return .stream(try await stream(video, source)) } catch StreamError.notStreamable {
          return .file(try await whole(video, source, isReadable: true))
        } catch AudioEngine.Problem.unsupported {
          return .file(try await whole(video, source, isReadable: false))
        }
      })
  }

  private func stream(_ video: String, _ source: SongSource) async throws -> SongStream {
    let stream = try await SongStream.open(
      in: partial.appending(path: UUID().uuidString, directoryHint: .isDirectory), session: session,
      length: source.length, address: source.address,
      whenWhole: { [weak self] in await self?.keep($0, as: video) })
    streams = streams.filter { $0.value.stream != nil }
    streams[video] = Weak(stream: stream)
    return stream
  }

  /// For what cannot be streamed.
  private func whole(_ video: String, _ source: SongSource, isReadable: Bool) async throws -> URL {
    // A folder to itself: the helper empties the one it is given.
    let partial = partial.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: partial) }
    let fetched = try await source.fetch(partial, isReadable)
    try Task.checkCancellation()
    return keep(fetched, as: video) ?? fetched
  }

  @discardableResult
  private func keep(_ fetched: URL, as video: String) -> URL? {
    let file = file(of: video)
    // One that is still read stays readable: it is the same file under another name.
    guard (try? FileManager.default.replaceItemAt(file, withItemAt: fetched)) != nil else { return nil }
    touch(file)
    Self.trim(folder, mostSongs: mostSongs, mostBytes: mostBytes)
    return file
  }

  /// The last one to leave stops it, if it is not done. It is forgotten at once, so that whoever comes back for the
  /// song starts another rather than waiting for one that was stopped.
  private func leave(_ video: String, _ task: Task<Source, any Error>, _ waiter: UUID) {
    guard openings[video]?.task == task, openings[video]?.waiting.remove(waiter) != nil,
      openings[video]?.waiting.isEmpty == true
    else { return }
    task.cancel()
    openings[video] = nil
  }

  // MARK: Files

  /// What plays goes on: a file that is open stays until it is closed.
  func clear() { try? FileManager.default.removeItem(at: folder) }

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
    if openings.isEmpty { try? FileManager.default.removeItem(at: partial) }
  }
}

extension SongStore {
  /// Deletes the songs of a folder that were used longest ago, until the rest fits.
  static func trim(_ folder: URL, mostSongs: Int, mostBytes: Int) {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
    let songs = files.compactMap { file -> (file: URL, date: Date, size: Int)? in
      guard file.pathExtension != "part", let values = try? file.resourceValues(forKeys: keys),
        values.isRegularFile == true
      else { return nil }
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
