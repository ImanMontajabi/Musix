import Foundation
import Synchronization

/// The sound of Telegram's songs: played while it comes down, kept in a small cache, and kept for good when asked to.
///
/// The helper writes the files; this decides which ones, where to, and how long they stay.
public actor TelegramSongs {
  public typealias Source = AudioEngine.Song.Source

  public enum Offline: Sendable, Equatable { case queued, downloading, ready, failed }

  /// Worth telling the person, who has gone on to something else by then.
  public enum Notice: Sendable, Equatable {
    case diskFull
    /// Deleted in Telegram before it had come down.
    case gone(title: String)
    case failed(title: String, TelegramError)
  }

  enum Event: Sendable {
    case offline([Track.ID: Offline])
    case notice(Notice)
    /// A song is whole, and this is what the helper says about it.
    case arrived(Track, JSONValue)
  }

  static let mostPerSong = 200 << 20

  /// A song on its way, and how many want it.
  private struct Download {
    let job: Int
    let task: Task<URL, any Error>
    /// Done once the helper has been asked for it, or never will be. Only then can it be asked for its address.
    let asked: Task<Void, Never>
    var users = 0
    var isForKeeps: Bool
  }

  /// What a stream holds: when the player lets go of it, this does of the download.
  private final class Lease: Sendable {
    private let action: Mutex<(@Sendable () -> Void)?>
    init(_ action: @escaping @Sendable () -> Void) { self.action = Mutex(action) }
    deinit { end() }

    /// Only the first time counts.
    func end() { action.withLock { $0.take() }?() }
  }

  private struct Weak { weak var stream: SongStream? }

  nonisolated let events: AsyncStream<Event>
  private let coming: AsyncStream<Event>.Continuation
  private let link: TelegramLink
  private let files: TelegramFiles
  private let art: TelegramArt
  private let cache: URL
  private let kept: URL
  private let session: URLSession
  private let mostSongs: Int
  private let mostBytes: Int
  /// Bytes that must stay free on the disk. The tests have their own.
  private let free: @Sendable () -> Int64
  private static let spared: Int64 = 500 << 20

  private var downloads: [Track.ID: Download] = [:]
  private var streams: [Track.ID: Weak] = [:]

  /// Every song to be kept, as 0.19.x describes them.
  private var pins: [Track.ID: JSONValue] = [:]
  private var queue: [Track.ID] = []
  private var failed: Set<Track.ID> = []
  private var active: Track.ID?

  init(
    link: TelegramLink, art: TelegramArt, profile: Profile, mostSongs: Int = 12, mostBytes: Int = 1 << 30,
    free: (@Sendable () -> Int64)? = nil
  ) {
    self.link = link
    self.art = art
    self.mostSongs = mostSongs
    self.mostBytes = mostBytes
    files = TelegramFiles(folder: profile.data.appending(path: "telegram", directoryHint: .isDirectory))
    cache = profile.cache.appending(path: "telegram-audio", directoryHint: .isDirectory)
    let kept = profile.data.appending(path: "telegram-offline", directoryHint: .isDirectory)
    self.kept = kept
    self.free = free ?? {
      let values = try? kept.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }
    // The helper serves on this Mac only: no proxy, and nothing to cache.
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    configuration.urlCache = nil
    session = URLSession(configuration: configuration)
    (events, coming) = AsyncStream.makeStream()
    for folder in [cache, kept] {
      try? FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      for file in Self.contents(of: folder) where file.pathExtension == "part" {
        try? FileManager.default.removeItem(at: file)
      }
    }
  }

  // MARK: Playing

  /// Nil when it has to come from Telegram.
  public nonisolated func file(of id: Track.ID) -> URL? { Self.file(of: id, in: kept) ?? Self.file(of: id, in: cache) }

  public func song(_ track: Track) async throws -> Source {
    if let file = file(of: track.id) {
      try? FileManager.default.setAttributes(
        [.modificationDate: Date.now], ofItemAtPath: file.path(percentEncoded: false))
      return .file(file)
    }
    if let stream = streams[track.id]?.stream, stream.error == nil { return .stream(stream) }
    let download = join(track), lease = Lease { Task { await self.leave(track.id, download.job) } }
    return try await withTaskCancellationHandler {
      do {
        let stream = try await SongStream.open(
          in: cache.appending(path: "streams/\(UUID().uuidString)", directoryHint: .isDirectory), session: session,
          length: track.length, address: { _ in try await self.address(of: track) }, lease: lease)
        streams = streams.filter { $0.value.stream != nil }
        streams[track.id] = Weak(stream: stream)
        return .stream(stream)
      } catch {
        try Task.checkCancellation()
        // One that cannot be streamed is played once it is whole, and one that cannot be had says here why.
        let file = try await download.task.value
        lease.end()
        return .file(file)
      }
    } onCancel: {
      lease.end()
    }
  }

  private func address(of track: Track) async throws -> StreamAddress {
    // The helper has gone meanwhile, and its address with it.
    if downloads[track.id] == nil {
      if file(of: track.id) != nil { throw StreamError.changed }
      _ = join(track)
    }
    guard let download = downloads[track.id] else { throw StreamError.lost }
    await download.asked.value
    let reply = try await link.ask("stream", ["fetchJob": .number(Double(download.job))])
    guard let url = reply["url"]?.string.flatMap({ URL(string: $0) }), url.host() == "127.0.0.1" else {
      throw StreamError.notStreamable
    }
    return StreamAddress(url: url)
  }

  // MARK: Downloading

  private func join(_ track: Track) -> Download {
    var download = downloads[track.id] ?? start(track, forKeeps: pins[track.id] != nil)
    download.users += 1
    downloads[track.id] = download
    return download
  }

  /// The last one to leave ends it, unless it is to be kept.
  private func leave(_ id: Track.ID, _ job: Int) {
    guard downloads[id]?.job == job else { return }
    downloads[id]?.users -= 1
    if downloads[id]?.users ?? 0 <= 0, downloads[id]?.isForKeeps == false { stop(id) }
  }

  private func stop(_ id: Track.ID) { downloads.removeValue(forKey: id)?.task.cancel() }

  private var lastJob = 0

  private func start(_ track: Track, forKeeps: Bool) -> Download {
    // Apart from the link's own numbers, which are the syncs'.
    lastJob += 1
    let job = 1_000_000 + lastJob, folder = forKeeps ? kept : cache
    let (sent, sending) = AsyncStream<Void>.makeStream()
    return Download(
      job: job,
      task: Task {
        defer { sending.finish() }
        return try await self.fetch(track, job: job, into: folder) { sending.finish() }
      },
      asked: Task { for await _ in sent {} }, isForKeeps: forKeeps)
  }

  private func fetch(
    _ track: Track, job: Int, into folder: URL, whenSent: @escaping @Sendable () -> Void
  ) async throws -> URL {
    guard case .telegram(let chat, let message) = track.origin else { throw StreamError.notStreamable }
    await link.hold()
    let result: Result<JSONValue, any Error>
    do {
      try await link.whenReady()
      var request: [String: JSONValue] = [
        "chatId": .string(chat), "messageId": .string(message), "name": .string(track.id),
        "directory": .string(folder.path(percentEncoded: false)), "limit": .number(Double(Self.mostPerSong)),
        "stream": .bool(true),
      ]
      // The one inside the file, if it has no cover yet.
      if art.file(track.id, chat) == nil {
        request["artDirectory"] = .string(art.makeFolder(of: chat).path(percentEncoded: false))
        request["artName"] = .string(track.id)
      }
      result = .success(try await link.ask("fetch", request, job: job, whenSent: whenSent))
    } catch { result = .failure(error) }
    await link.release()
    if downloads[track.id]?.job == job { downloads[track.id] = nil }
    do {
      let reply = try result.get()
      // The helper is trusted with the account, not with where files go.
      guard let file = Self.file(of: track.id, in: folder) else { throw TelegramError.noReply }
      if folder == cache { SongStore.trim(cache, mostSongs: mostSongs, mostBytes: mostBytes) }
      coming.yield(.arrived(track, reply))
      keptOne(track.id, file, nil)
      return file
    } catch {
      keptOne(track.id, nil, error)
      throw error
    }
  }

  // MARK: Keeping

  /// Everything that is to be kept, whether or not it is there yet.
  var keeping: [Track.ID: Offline] {
    let there = Self.ids(in: kept)
    return pins.keys.reduce(into: [:]) { states, id in
      states[id] =
        there.contains(id) ? .ready : active == id ? .downloading : failed.contains(id) ? .failed : .queued
    }
  }

  func load() { pins = files.read([Track.ID: JSONValue].self, "offline.json") ?? [:] }

  /// Takes up what last time left undone, and says what there is.
  func resume() {
    let there = Self.ids(in: kept)
    queue = pins.keys.filter { !there.contains($0) }.sorted()
    report()
    keepNext()
  }

  /// Asking again for one that failed tries it again.
  func keep(_ tracks: [Track], account: String) {
    guard free() >= Self.spared else {
      coming.yield(.notice(.diskFull))
      return
    }
    for track in tracks {
      guard case .telegram(let chat, let message) = track.origin else { continue }
      if pins[track.id] == nil {
        pins[track.id] = Self.pin(track, chat: chat, message: message, account: account)
      }
      failed.remove(track.id)
      guard Self.file(of: track.id, in: kept) == nil, active != track.id, !queue.contains(track.id) else { continue }
      if let file = Self.file(of: track.id, in: cache), copy(file) { continue }
      queue.append(track.id)
    }
    files.write(pins, "offline.json")
    report()
    keepNext()
  }

  func stopKeeping(_ ids: some Sequence<Track.ID>) {
    for id in ids {
      pins[id] = nil
      failed.remove(id)
      queue.removeAll { $0 == id }
      if active == id { active = nil }
      if downloads[id]?.isForKeeps == true { stop(id) }
      for file in Self.files(of: id, in: kept) { try? FileManager.default.removeItem(at: file) }
    }
    files.write(pins, "offline.json")
    report()
    keepNext()
  }

  /// Telegram has answered, so what could not be had may be worth another try.
  func retryFailed() {
    queue += failed.filter { pins[$0] != nil && !queue.contains($0) }.sorted()
    failed = []
    report()
    keepNext()
  }

  /// Everything of a chat, or of all of them: its last source is gone, or the account.
  func forget(chat: String?) {
    let ids = pins.filter { chat == nil || $0.value["remoteId"]?.string?.hasPrefix("\(chat!):") == true }.keys
    stopKeeping(Array(ids))
    if chat == nil { clearCache() }
  }

  func clearCache() {
    for (id, download) in downloads where !download.isForKeeps { stop(id) }
    for file in Self.contents(of: cache) { try? FileManager.default.removeItem(at: file) }
  }

  /// One at a time, so that the song somebody wants to hear does not have to share with a whole playlist.
  private func keepNext() {
    guard active == nil, !queue.isEmpty else { return }
    guard free() >= Self.spared else {
      // Let go of, rather than left to fill the disk later.
      for id in queue { pins[id] = nil }
      queue = []
      files.write(pins, "offline.json")
      report()
      coming.yield(.notice(.diskFull))
      return
    }
    // One that is on its way to the cache is copied when it gets there.
    guard let place = queue.firstIndex(where: { downloads[$0] == nil }) else { return }
    let id = queue.remove(at: place)
    guard let track = pins[id].flatMap({ Track(row: $0) { _ in nil } }) else { return keepNext() }
    active = id
    downloads[id] = start(track, forKeeps: true)
    report()
  }

  private func keptOne(_ id: Track.ID, _ file: URL?, _ error: (any Error)?) {
    defer { keepNext() }
    guard let pin = pins[id] else { return }
    let wasActive = active == id
    if wasActive { active = nil }
    if let file {
      queue.removeAll { $0 == id }
      if Self.file(of: id, in: kept) == nil, !copy(file) { failed.insert(id) }
      return report()
    }
    guard wasActive, let error, !(error is CancellationError) else { return }
    let title = pin["title"]?.string ?? ""
    if case TelegramError.gone = error {
      pins[id] = nil
      files.write(pins, "offline.json")
      coming.yield(.notice(.gone(title: title)))
    } else {
      failed.insert(id)
      // The others would fail for the same reason, one after the other.
      failed.formUnion(queue)
      queue = []
      coming.yield(.notice(.failed(title: title, error as? TelegramError ?? .noReply)))
    }
    report()
  }

  private func copy(_ file: URL) -> Bool {
    let target = kept.appending(path: file.lastPathComponent)
    return (try? FileManager.default.copyItem(at: file, to: target)) != nil
  }

  private func report() { coming.yield(.offline(keeping)) }

  private static func pin(_ track: Track, chat: String, message: String, account: String) -> JSONValue {
    var row: [String: JSONValue] = [
      "id": .string(track.id), "source": .string("telegram"), "kind": .string("song"),
      "server": .string("telegram:\(account)"), "remoteId": .string("\(chat):\(message)"),
      "title": .string(track.title), "artist": .string(track.artist), "album": .string(track.album),
      "telegramChat": .string(chat), "telegramMessage": .string(message),
    ]
    if let length = track.length { row["seconds"] = .number(length) }
    if track.isTitleFromFileName { row["titleFromName"] = .bool(true) }
    return .object(row)
  }

  // MARK: Files

  private static func contents(of folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
  }

  private static func ids(in folder: URL) -> Set<Track.ID> {
    Set(contents(of: folder).filter { $0.pathExtension != "part" }.map { $0.deletingPathExtension().lastPathComponent })
  }

  /// The extension is the song's own, and not known before.
  private static func files(of id: Track.ID, in folder: URL) -> [URL] {
    contents(of: folder).filter { $0.deletingPathExtension().lastPathComponent == id }
  }

  private static func file(of id: Track.ID, in folder: URL) -> URL? {
    files(of: id, in: folder).first { $0.pathExtension != "part" }
  }
}
