import Foundation
import Observation

/// The Telegram account and the chats whose songs are playlists.
///
/// A source of its own, not one of the music servers: it has none of what those have, and one can be signed in to both.
@MainActor @Observable
public final class Telegram {
  public typealias State = TelegramLink.State

  /// What a source is doing, when it is not just there.
  public enum Activity: Sendable, Equatable {
    case queued
    case syncing(found: Int)
    /// Telegram asked for a pause.
    case waiting(seconds: Int)
    case failed(TelegramError)
    /// Telegram lists only so many: there are more.
    case incomplete(found: Int)
  }

  /// The library the songs go to. It answers nil while it cannot be changed.
  public struct Shelf {
    let change: (_ body: (inout Library) -> Bool) -> Bool?
    /// Goes over the songs that are lined up to be played, which are copies.
    let updateQueue: (_ body: (inout Track) -> Void) -> Void

    public init(
      change: @escaping (_ body: (inout Library) -> Bool) -> Bool?,
      updateQueue: @escaping (_ body: (inout Track) -> Void) -> Void = { _ in }
    ) {
      self.change = change
      self.updateQueue = updateQueue
    }

    func update(_ ids: Set<Track.ID>, _ body: (inout Track) -> Void) {
      _ = change {
        $0.update(ids, body)
        return true
      }
      updateQueue { if ids.contains($0.id) { body(&$0) } }
    }

    func forgetArtwork() {
      _ = change {
        $0.forgetTelegramArtwork()
        return true
      }
      updateQueue { if case .telegram = $0.origin { $0.artwork = nil } }
    }
  }

  public private(set) var state = State.closed
  /// Who was signed in last time, known before the helper runs.
  public private(set) var account: TelegramLink.Account?
  public private(set) var sources: [TelegramSource] = []
  public private(set) var activities: [TelegramSource.ID: Activity] = [:]
  public let isAvailable: Bool
  /// Songs that are kept offline or on their way to be.
  public private(set) var offline: [Track.ID: TelegramSongs.Offline] = [:]
  /// What happened to one of them while nobody was looking.
  public var notice: TelegramSongs.Notice?
  @ObservationIgnored public let songs: TelegramSongs

  @ObservationIgnored let link: TelegramLink
  @ObservationIgnored private let files: TelegramFiles
  @ObservationIgnored private let art: TelegramArt
  @ObservationIgnored private let shelf: Shelf
  @ObservationIgnored private var syncs: [TelegramSource.ID: Task<Void, Never>] = [:]
  /// One after the other: Telegram is quick to ask for a pause.
  @ObservationIgnored private var lastSync: Task<Void, Never>?
  @ObservationIgnored private var tags: [Track.ID: TelegramTags] = [:]
  @ObservationIgnored private var listening: [Task<Void, Never>] = []
  /// Covers that have come and are not in the library yet: they come by the screenful.
  @ObservationIgnored private var covers: [Track.ID: URL] = [:]

  public convenience init(bridge: HelperBridge, profile: Profile, credentials: TelegramCredentials?, shelf: Shelf) {
    let folder = profile.data.appending(path: "telegram", directoryHint: .isDirectory)
    self.init(
      link: TelegramLink(bridge: bridge, folder: folder, credentials: credentials), profile: profile,
      isAvailable: credentials != nil, shelf: shelf)
  }

  init(link: TelegramLink, profile: Profile, isAvailable: Bool = true, shelf: Shelf) {
    self.link = link
    self.shelf = shelf
    self.isAvailable = isAvailable
    files = TelegramFiles(folder: profile.data.appending(path: "telegram", directoryHint: .isDirectory))
    art = TelegramArt(link: link, profile: profile)
    songs = TelegramSongs(link: link, art: art, profile: profile)
    listening = [
      Task { [weak self, states = link.states] in
        for await state in states { self?.changed(to: state) }
      },
      Task { [weak self, events = songs.events] in
        for await event in events { self?.hear(event) }
      },
    ]
  }

  private func changed(to new: State) {
    state = new
    switch new {
    case .ready(let who):
      if let account, account.id != who.id, !account.id.isEmpty { forgetAccount() }
      account = who
      Task { await songs.resume() }
    case .needsPhone:
      // Signed out, here or from another device.
      if account != nil { forgetAccount() }
    default: break
    }
  }

  private func forgetAccount() {
    syncs.values.forEach { $0.cancel() }
    account = nil
    tags = [:]
    files.save(tags)
    forget(chat: nil)
  }

  private func forget(chat: String?) {
    Task {
      await songs.forget(chat: chat)
      await art.forget(chat: chat)
    }
    guard chat == nil else { return }
    covers = [:]
    shelf.forgetArtwork()
  }

  /// Everything that can be had from Telegram again. What is kept offline stays.
  public func clearCache() async {
    await songs.clearCache()
    await art.forget(chat: nil)
    covers = [:]
    shelf.forgetArtwork()
  }

  /// Takes up where the last run left off. After the library has been opened: an import brings these files along, and
  /// whatever was written before it would be written over them.
  public func start() async {
    account = files.account()
    sources = files.sources()
    tags = files.tags()
    await art.load()
    await songs.load()
    offline = await songs.keeping
    if account != nil, offline.values.contains(where: { $0 != .ready }) { await songs.resume() }
  }

  // MARK: Signing in

  /// Keeps the helper up until the task is cancelled: while somebody is looking at the account.
  public func stayOpen() async {
    await whileOpen { while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) } }
  }

  func whileOpen(_ body: () async -> Void) async {
    await link.hold()
    await body()
    await link.release()
  }

  public func submit(phone: String) async throws { try await link.ask("phone", ["phone": .string(phone)]) }
  public func submit(code: String) async throws { try await link.ask("code", ["code": .string(code)]) }
  public func submit(password: String) async throws { try await link.ask("password", ["password": .string(password)]) }
  /// To another phone number.
  public func goBack() async throws { try await link.ask("back") }
  public func signOut() async throws { try await link.ask("logout") }
  public func retry() async { await link.retry() }

  // MARK: Choosing

  public func chats() async throws -> [TelegramChat] {
    try await working { link in
      try await link.ask("dialogs")["dialogs"]?.array.compactMap(TelegramChat.init) ?? []
    }
  }

  public func topics(of chat: TelegramChat) async throws -> [TelegramTopic] {
    try await working { link in
      (try await link.ask("topics", ["chatId": .string(chat.id)])["topics"]?.array ?? []).compactMap { row in
        row["topicId"]?.telegramID.map { TelegramTopic(id: $0, title: row["title"]?.string ?? "") }
      }
    }
  }

  /// A public channel by its @name or link.
  public func chat(named query: String) async throws -> TelegramChat {
    let chat = try await working { link in
      try await link.ask("resolve", ["query": .string(query)])["chat"].flatMap(TelegramChat.init)
    }
    guard let chat else { throw TelegramError.noReply }
    return chat
  }

  private func working<Value: Sendable>(
    _ body: @Sendable (TelegramLink) async throws -> Value
  ) async throws -> Value {
    await link.hold()
    do {
      try await link.whenReady()
      let value = try await body(link)
      await link.release()
      return value
    } catch {
      await link.release()
      throw error
    }
  }

  // MARK: Sources

  public func add(_ source: TelegramSource) {
    guard !sources.contains(where: { $0.key == source.key }) else { return }
    sources.append(source)
    files.save(sources)
    refresh(source)
  }

  /// Its playlist goes too. The songs kept of the chat go with its last source.
  public func remove(_ source: TelegramSource) {
    syncs[source.key]?.cancel()
    syncs[source.key] = nil
    activities[source.key] = nil
    sources.removeAll { $0.key == source.key }
    files.save(sources)
    _ = shelf.change { library in
      library.playlists.removeAll { $0.id == source.playlistID }
      return true
    }
    if !sources.contains(where: { $0.chatId == source.chatId }) { forget(chat: source.chatId) }
  }

  public func refreshAll(inFull: Bool = false) { sources.forEach { refresh($0, inFull: inFull) } }

  /// Asks only for what is new, unless `inFull`: only that notices what was deleted in Telegram.
  public func refresh(_ source: TelegramSource, inFull: Bool = false) {
    let key = source.key
    guard syncs[key] == nil, sources.contains(where: { $0.key == key }) else { return }
    activities[key] = .queued
    let before = lastSync
    let sync = Task {
      await before?.value
      if !Task.isCancelled { await synchronise(key, inFull: inFull) }
      // One that was removed and added again has another by now.
      if Task.isCancelled { if activities[key] != nil, syncs[key] == nil { activities[key] = nil } } else { syncs[key] = nil }
    }
    syncs[key] = sync
    lastSync = sync
  }

  public func cancelRefresh(_ source: TelegramSource) {
    syncs.removeValue(forKey: source.key)?.cancel()
    activities[source.key] = nil
  }

  private func synchronise(_ key: TelegramSource.ID, inFull: Bool) async {
    guard let source = sources.first(where: { $0.key == key }) else { return }
    activities[key] = .syncing(found: 0)
    let mark = inFull ? nil : source.mark
    let (rows, coming) = AsyncStream<(String, JSONValue)>.makeStream()
    var songs: [Track] = []
    // Let go of before the source is done: whoever sees that it is can refresh it again at once.
    await link.hold()
    do {
      try await link.whenReady()
      let link = link, number = await link.nextNumber()
      async let asked = {
        defer { coming.finish() }
        return try await link.ask(
          "sync",
          [
            "chatId": .string(source.chatId), "topicId": .string(source.topicId),
            "minId": .number(Double(mark ?? 0)),
          ], job: number
        ) { coming.yield(($0, $1)) }
      }()
      for await (event, message) in rows { hear(event, message, source, &songs) }
      let reply = try await asked
      await link.release()
      finish(source, songs, wasIncremental: mark != nil, reply)
    } catch {
      coming.finish()
      await link.release()
      // What arrived is kept, but not taken for all there is.
      if !songs.isEmpty { put(songs, of: source, isAll: false, isNewOnly: mark != nil) }
      if !(error is CancellationError), !Task.isCancelled {
        activities[key] = .failed(error as? TelegramError ?? .noReply)
      }
    }
  }

  private func hear(_ event: String, _ message: JSONValue, _ source: TelegramSource, _ songs: inout [Track]) {
    guard !Task.isCancelled, let account else { return }
    switch event {
    case "songs":
      songs += (message["songs"]?.array ?? []).compactMap {
        Track(telegram: $0, in: source, account: account.id, learned: tags)
      }
      activities[source.key] = .syncing(found: songs.count)
    case "wait":
      let seconds = message["seconds"]?.count
      activities[source.key] = seconds.map { .waiting(seconds: $0) } ?? .syncing(found: songs.count)
    default: break
    }
  }

  private func finish(_ source: TelegramSource, _ songs: [Track], wasIncremental: Bool, _ reply: JSONValue) {
    guard let index = sources.firstIndex(where: { $0.key == source.key }) else { return }
    let ranToEnd = reply["complete"]?.bool ?? true
    activities[source.key] = ranToEnd ? nil : .incomplete(found: songs.count)
    guard put(songs, of: source, isAll: ranToEnd && !wasIncremental, isNewOnly: wasIncremental) else {
      // Its playlist was deleted: what is new is not the whole of it.
      sources[index].lastMessageId = 0
      files.save(sources)
      Task {
        // Once this one is out of the way.
        await syncs[source.key]?.value
        refresh(source, inFull: true)
      }
      return
    }
    sources[index].count = (wasIncremental ? source.count : 0) + songs.count
    sources[index].syncedAt = Date.now.timeIntervalSince1970.rounded()
    // Where the next refresh goes on from. One that stopped early has left some out in between.
    if ranToEnd {
      let newest = reply["maxId"]?.double.flatMap { Int64(exactly: $0) } ?? 0
      sources[index].lastMessageId = max(newest, wasIncremental ? source.lastMessageId : 0)
      sources[index].syncVersion = TelegramSource.currentSync
    } else {
      sources[index].lastMessageId = 0
    }
    files.save(sources)
    Task {
      await showPhoto(of: source)
      // Telegram has answered, so what could not be had is worth another try.
      await self.songs.retryFailed()
    }
  }

  @discardableResult
  private func put(_ songs: [Track], of source: TelegramSource, isAll: Bool, isNewOnly: Bool) -> Bool {
    let kept = Set(offline.filter { $0.value == .ready }.keys)
    return shelf.change { $0.merge(songs, of: source, isAll: isAll, isNewOnly: isNewOnly, keeping: kept) } ?? true
  }

  // MARK: Keeping

  public func keepOffline(_ tracks: [Track]) async {
    guard let account else { return notice = .failed(title: tracks.first?.title ?? "", .signedOut) }
    await songs.keep(tracks, account: account.id)
  }

  public func stopKeeping(_ tracks: [Track]) async { await songs.stopKeeping(tracks.map(\.id)) }

  private func hear(_ event: TelegramSongs.Event) {
    switch event {
    case .offline(let states): offline = states
    case .notice(let notice): self.notice = notice
    case .arrived(let track, let reply):
      if let tags = reply["tags"] { learn(tags, about: track) }
      if case .telegram(let chat, _) = track.origin, let cover = art.file(track.id, chat) { show(cover, for: track.id) }
    }
  }

  // MARK: Covers

  /// For a song that is on the screen. Cancelled when it no longer is.
  public func findCover(of track: Track) async {
    if let artwork = track.artwork, FileManager.default.fileExists(atPath: artwork.path(percentEncoded: false)) { return }
    // Without an account only what is there already can be found.
    guard account != nil, let cover = await art.cover(of: track), cover != track.artwork else { return }
    show(cover, for: track.id)
  }

  private func show(_ cover: URL, for id: Track.ID) {
    let isWaiting = !covers.isEmpty
    covers[id] = cover
    guard !isWaiting else { return }
    Task {
      try? await Task.sleep(for: .milliseconds(250))
      let covers = covers
      self.covers = [:]
      shelf.update(Set(covers.keys)) { $0.artwork = covers[$0.id] }
    }
  }

  private func showPhoto(of source: TelegramSource) async {
    guard let photo = await art.photo(of: source.chatId) else { return }
    _ = shelf.change { library in
      for index in library.playlists.indices where library.playlists[index].id == source.playlistID {
        // One the person chose stays.
        guard library.playlists[index].artwork == nil || library.playlists[index].isArtworkAutomatic else { continue }
        library.playlists[index].artwork = photo
        library.playlists[index].isArtworkAutomatic = true
      }
      return true
    }
  }

  // MARK: What a file says

  /// A file that has come down knows more about its song than the message did.
  func learn(_ row: JSONValue, about track: Track) {
    var learned = tags[track.id] ?? TelegramTags(), changed = track
    let said = TelegramText.clean(title: row["title"]?.string ?? "", artist: row["artist"]?.string ?? "")
    if track.length == nil, let seconds = row["seconds"]?.length {
      learned.seconds = seconds
      changed.length = seconds
    }
    if track.artist.isEmpty, !said.artist.isEmpty {
      learned.artist = said.artist
      changed.artist = said.artist
    }
    if track.isTitleFromFileName, row["title"]?.string != nil {
      learned.title = said.title
      changed.title = said.title
      changed.isTitleFromFileName = false
    }
    guard changed != track else { return }
    tags[track.id] = learned
    files.save(tags)
    shelf.update([track.id]) {
      $0.length = changed.length
      $0.artist = changed.artist
      $0.title = changed.title
      $0.isTitleFromFileName = changed.isTitleFromFileName
    }
  }
}

/// The small files in `<data>/telegram`, beside the session.
struct TelegramFiles {
  let folder: URL

  /// Written by the helper, and deleted by it when the account is signed out.
  func account() -> TelegramLink.Account? {
    read(JSONValue.self, "account.json").map {
      .init(id: $0["userId"]?.telegramID ?? "", name: $0["name"]?.string ?? "", username: $0["username"]?.string ?? "")
    }
  }
  func sources() -> [TelegramSource] { read([TelegramSource].self, "sources.json") ?? [] }
  func tags() -> [Track.ID: TelegramTags] { read([Track.ID: TelegramTags].self, "tags.json") ?? [:] }

  func save(_ sources: [TelegramSource]) { write(sources, "sources.json") }
  func save(_ tags: [Track.ID: TelegramTags]) { write(tags, "tags.json") }

  func read<Value: Decodable>(_ type: Value.Type, _ name: String) -> Value? {
    (try? Data(contentsOf: folder.appending(path: name))).flatMap { try? JSONDecoder().decode(type, from: $0) }
  }

  func write(_ value: some Encodable, _ name: String) {
    try? FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    if let data = try? JSONEncoder().encode(value) { try? PrivateFile.write(data, to: folder.appending(path: name)) }
  }
}
