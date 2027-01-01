import Foundation

/// The covers of Telegram's songs and the photos of its chats, one at a time: they are small, and Telegram's limits
/// are on how many requests come at once.
///
/// Whoever shows a song asks for its cover and cancels when it is out of sight, so what is waiting is what is seen.
actor TelegramArt {
  private static let mostRemembered = 20_000

  private let link: TelegramLink
  private let files: TelegramFiles
  private nonisolated let folder: URL
  private let mostFiles: Int
  private let mostBytes: Int
  /// Songs with no picture anywhere, oldest first. Asking again would be for nothing.
  private var without: [Track.ID] = []
  private var isWithout: Set<Track.ID> = []
  /// Tried in this run, and not worth another try before the next.
  private var failed: Set<String> = []
  private var last: Task<Void, Never>?

  init(link: TelegramLink, profile: Profile, mostFiles: Int = 2000, mostBytes: Int = 64 << 20) {
    self.link = link
    self.mostFiles = mostFiles
    self.mostBytes = mostBytes
    files = TelegramFiles(folder: profile.data.appending(path: "telegram", directoryHint: .isDirectory))
    folder = profile.cache.appending(path: "telegram-art", directoryHint: .isDirectory)
  }

  func load() {
    without = files.read([Track.ID].self, "noart.json") ?? []
    isWithout = Set(without)
  }

  /// Nil when there is none, or none can be had now.
  func cover(of track: Track) async -> URL? {
    guard case .telegram(let chat, let message) = track.origin else { return nil }
    if let file = file(track.id, chat) { return file }
    guard !isWithout.contains(track.id) else { return nil }
    return await inTurn {
      // It may have come with the song while this waited.
      if let file = self.file(track.id, chat) { return file }
      let found = await self.fetch(
        ["kind": .string("thumb"), "messageId": .string(message)], name: track.id, chat: chat)
      if case .success(nil) = found { self.remember(without: track.id) }
      self.trim()
      return try? found.get()
    }
  }

  /// Asked for again after a week, in case the chat has another.
  func photo(of chat: String) async -> URL? {
    if let file = file("cover", chat),
      let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
      date.timeIntervalSinceNow > -7 * 24 * 60 * 60
    { return file }
    return await inTurn { try? await self.fetch(["kind": .string("photo")], name: "cover", chat: chat).get() }
      ?? file("cover", chat)
  }

  /// Where the helper may put the picture it finds inside a song.
  nonisolated func makeFolder(of chat: String) -> URL {
    let folder = folder(of: chat)
    try? FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return folder
  }

  nonisolated func file(_ name: String, _ chat: String) -> URL? {
    ["jpg", "png", "webp"].map { folder(of: chat).appending(path: "\(name).\($0)") }
      .first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
  }

  func forget(chat: String?) {
    try? FileManager.default.removeItem(at: chat.map { folder(of: $0) } ?? folder)
    guard chat == nil else { return }
    failed = []
    without = []
    isWithout = []
    files.write(without, "noart.json")
  }

  private nonisolated func folder(of chat: String) -> URL {
    let name = chat.replacing("-", with: "n").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    return folder.appending(path: "c\(name)", directoryHint: .isDirectory)
  }

  private func inTurn<Value: Sendable>(_ body: () async -> Value?) async -> Value? {
    let (running, end) = AsyncStream<Void>.makeStream()
    let before = last
    last = Task { for await _ in running {} }
    defer { end.finish() }
    await before?.value
    return Task.isCancelled ? nil : await body()
  }

  private func fetch(
    _ what: [String: JSONValue], name: String, chat: String
  ) async -> Result<URL?, any Error> {
    guard !failed.contains("\(chat)/\(name)") else { return .failure(TelegramError.noReply) }
    let folder = makeFolder(of: chat)
    var request = what
    request["chatId"] = .string(chat)
    request["name"] = .string(name)
    request["directory"] = .string(folder.path(percentEncoded: false))
    await link.hold()
    let result: Result<URL?, any Error>
    do {
      try await link.whenReady()
      let said = try await link.ask("art", request)["file"]?.string
      let file = self.file(name, chat)
      // The helper is trusted with the account, not with where files go.
      result = said != nil && file == nil ? .failure(TelegramError.noReply) : .success(said == nil ? nil : file)
    } catch {
      result = .failure(error)
      if case TelegramError.failed = error { failed.insert("\(chat)/\(name)") }
    }
    await link.release()
    return result
  }

  private func remember(without id: Track.ID) {
    guard isWithout.insert(id).inserted else { return }
    without.append(id)
    if without.count > Self.mostRemembered { isWithout.remove(without.removeFirst()) }
    files.write(without, "noart.json")
  }

  /// Oldest first. A chat's own photo is not counted: without it the playlist loses its face.
  func trim() {
    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    var pictures: [(file: URL, date: Date, size: Int)] = []
    let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
    while let file = all?.nextObject() as? URL {
      guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
        file.deletingPathExtension().lastPathComponent != "cover"
      else { continue }
      pictures.append((file, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0))
    }
    var bytes = 0
    for (index, picture) in pictures.sorted(by: { $0.date > $1.date }).enumerated() {
      bytes += picture.size
      if index >= mostFiles || bytes > mostBytes { try? FileManager.default.removeItem(at: picture.file) }
    }
  }
}
