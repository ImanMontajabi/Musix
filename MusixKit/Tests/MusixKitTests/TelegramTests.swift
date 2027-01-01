import Foundation
import Testing

@testable import MusixKit

@MainActor final class FakeShelf {
  var library = Library()
  var isOpen = true
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct TelegramTests {
  private func make(_ setup: TelegramSetup, _ shelf: FakeShelf, mode: String = "") async -> Telegram {
    let telegram = Telegram(
      link: setup.link(mode: mode), profile: setup.profile,
      shelf: .init { body in shelf.isOpen ? body(&shelf.library) : nil })
    await telegram.start()
    return telegram
  }
  private func until(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<2000 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
  private func syncs(_ setup: TelegramSetup) -> [String] {
    ((try? String(contentsOf: setup.folder.appending(path: "syncs.log"), encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }
  private let news = TelegramSource(chat: .init(id: "-1001", title: "News", kind: .channel, username: "news"))
  private let friends = TelegramSource(chat: .init(id: "-1002", title: "Friends", kind: .group, username: ""))
  private let forum = TelegramChat(id: "-1003", title: "Forum", kind: .forum, username: "")

  @Test func theIDsAreThoseOfTheOldVersion() {
    // printf 'telegram:4242\n-1001:1000' | shasum
    #expect(Track.telegramID(account: "4242", chat: "-1001", message: "1000") == "tg_072da3da823f875662f3a006")
  }

  @Test func chatsTopicsAndPublicChannelsAreFound() async throws {
    let setup = try TelegramSetup(signedIn: true), telegram = await make(setup, FakeShelf())
    let chats = try await telegram.chats()
    #expect(chats.map(\.id) == ["4242", "-1001", "-1002", "-1003"])
    #expect(chats.map(\.kind) == [.saved, .channel, .group, .forum])
    #expect(try await telegram.topics(of: chats[3]).map(\.title) == ["Jazz", "Rock"])
    #expect(try await telegram.chat(named: "https://t.me/public_music").title == "Public Music")
    await #expect(throws: TelegramError.failed("There is no public channel called @nobody.")) {
      try await telegram.chat(named: "@nobody")
    }
  }

  @Test func aSourceBecomesAPlaylistAndARefreshAddsWhatIsNew() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(news)
    telegram.add(news)
    #expect(telegram.sources.count == 1)
    var sawPause = false
    #expect(await until {
      if case .waiting = telegram.activities["-1001"] { sawPause = true }
      return telegram.sources[0].lastSync != nil
    })
    #expect(sawPause)
    let playlist = try #require(shelf.library.playlists.first)
    #expect(playlist.id == "telegram:-1001" && playlist.title == "News" && playlist.telegramKey == "-1001")
    #expect(Set(playlist.tracks.map(\.id)).count == 250)
    #expect(playlist.tracks[0].origin == .telegram(chat: "-1001", message: "1000"))
    #expect(playlist.tracks[0].album == "News" && playlist.tracks[0].length == 180)
    #expect(telegram.sources[0].mark == 1249)

    try Data("3".utf8).write(to: setup.folder.appending(path: "more"))
    shelf.library.playlists[0].title = "My name for it"
    telegram.refresh(telegram.sources[0])
    #expect(await until { telegram.sources[0].count == 253 })
    #expect(shelf.library.playlists[0].tracks.count == 253)
    #expect(shelf.library.playlists[0].title == "My name for it")
    #expect(telegram.sources[0].mark == 1252)
    #expect(syncs(setup) == ["-1001 0", "-1001 1249"])
    // Another start of the app knows all of it.
    #expect(await make(setup, shelf).sources == telegram.sources)
  }

  @Test func onlyAFullSyncNoticesWhatIsGoneAndItLeavesKeptSongs() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(friends)
    #expect(await until { telegram.sources[0].lastSync != nil })
    var gone = shelf.library.playlists[0].tracks[0], kept = gone
    gone.id = "tg_gone"
    kept.id = "tg_kept"
    shelf.library.playlists[0].tracks += [gone, kept]
    // Kept offline: its file is there.
    TelegramFiles(folder: setup.folder).write(["tg_kept": JSONValue.object([:])], "offline.json")
    let folder = setup.profile.data.appending(path: "telegram-offline")
    try Data("song".utf8).write(to: folder.appending(path: "tg_kept.mp3"))
    let later = await make(setup, shelf)
    later.refresh(later.sources[0])
    #expect(await until { later.activities.isEmpty && syncs(setup).count == 2 })
    #expect(shelf.library.playlists[0].tracks.count == 6)
    later.refresh(later.sources[0], inFull: true)
    #expect(await until { later.activities.isEmpty && syncs(setup).count == 3 })
    #expect(shelf.library.playlists[0].tracks.count == 5)
    #expect(shelf.library.playlists[0].tracks.last?.id == "tg_kept")
    #expect(syncs(setup).last == "-1002 0")
  }

  @Test func aDeletedPlaylistComesBackWhole() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(friends)
    #expect(await until { telegram.sources[0].lastSync != nil })
    shelf.library.playlists = []
    telegram.refresh(telegram.sources[0])
    #expect(await until { shelf.library.playlists.first?.tracks.count == 4 })
    #expect(syncs(setup) == ["-1002 0", "-1002 1003", "-1002 0"])
  }

  @Test func whatAnImportBringsIsTakenUpAndNotWrittenOver() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf()
    let telegram = Telegram(
      link: setup.link(), profile: setup.profile, shelf: .init { body in body(&shelf.library) })
    // The import comes after the app has made everything, and before it starts.
    let files = TelegramFiles(folder: setup.folder)
    files.save([friends])
    files.write(["tg_kept": JSONValue.object(["remoteId": .string("-1002:1")])], "offline.json")
    try Data("song".utf8).write(to: setup.profile.data.appending(path: "telegram-offline/tg_kept.mp3"))
    await telegram.start()
    #expect(telegram.sources.map(\.key) == ["-1002"] && telegram.offline == ["tg_kept": .ready])
    telegram.refresh(friends)
    #expect(await until { shelf.library.playlists.first?.tracks.count == 4 })
    let track = shelf.library.playlists[0].tracks[0]
    await telegram.keepOffline([track])
    #expect(await until { telegram.offline == ["tg_kept": .ready, track.id: .ready] })
    #expect(files.read([String: JSONValue].self, "offline.json")?.count == 2)
  }

  @Test func aTopicIsASourceOfItsOwn() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(TelegramSource(chat: forum, topic: .init(id: "11", title: "Jazz")))
    telegram.add(TelegramSource(chat: forum))
    #expect(await until { telegram.sources.allSatisfy { $0.lastSync != nil } })
    #expect(shelf.library.playlists.map(\.id) == ["telegram:-1003/11", "telegram:-1003"])
    #expect(shelf.library.playlists.map(\.title) == ["Forum › Jazz", "Forum"])
    let photo = setup.profile.cache.appending(path: "telegram-art/cn1003/cover.png").path(percentEncoded: false)
    #expect(await until { shelf.library.playlists.allSatisfy { $0.artwork != nil } })
    telegram.remove(telegram.sources[0])
    try await Task.sleep(for: .milliseconds(200))
    #expect(FileManager.default.fileExists(atPath: photo) && shelf.library.playlists.count == 1)
    telegram.remove(telegram.sources[0])
    #expect(await until { !FileManager.default.fileExists(atPath: photo) })
    #expect(shelf.library.playlists.isEmpty)
  }

  @Test func theSongsOnTheScreenGetTheirCovers() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(friends)
    #expect(await until { telegram.sources[0].lastSync != nil })
    // The scripted account has one for the first and the third song, and no photo of this chat.
    let tracks = shelf.library.playlists[0].tracks
    shelf.library.favourites = [tracks[0]]
    for track in tracks { await telegram.findCover(of: track) }
    #expect(await until { shelf.library.playlists[0].tracks[2].artwork != nil })
    #expect(shelf.library.playlists[0].tracks.map { $0.artwork != nil } == [true, false, true, false])
    #expect(shelf.library.favourites[0].artwork != nil && shelf.library.playlists[0].artwork == nil)
    func asked() -> Int {
      ((try? String(contentsOf: setup.folder.appending(path: "art.log"), encoding: .utf8)) ?? "")
        .split(separator: "\n").filter { $0.hasPrefix("thumb") }.count
    }
    #expect(asked() == 4)
    // Neither those it has nor those without one are asked for again, in another run either.
    let again = await make(setup, shelf)
    for track in shelf.library.playlists[0].tracks { await again.findCover(of: track) }
    #expect(asked() == 4)
    await telegram.clearCache()
    #expect(shelf.library.playlists[0].tracks.allSatisfy { $0.artwork == nil })
  }

  @Test func aCoverOutOfSightIsNotFetched() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(friends)
    #expect(await until { telegram.sources[0].lastSync != nil })
    let tracks = shelf.library.playlists[0].tracks
    let rows = tracks.map { track in Task { await telegram.findCover(of: track) } }
    rows[2].cancel()
    for row in rows { await row.value }
    try await Task.sleep(for: .milliseconds(400))
    #expect(shelf.library.playlists[0].tracks[2].artwork == nil)
    #expect(shelf.library.playlists[0].tracks[0].artwork != nil)
  }

  @Test func signingOutLeavesNothingOfTheAccountBehind() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(friends)
    #expect(await until { telegram.sources[0].lastSync != nil })
    let track = shelf.library.playlists[0].tracks[0]
    await telegram.keepOffline([track])
    #expect(await until { telegram.offline[track.id] == .ready })
    await telegram.whileOpen {
      #expect(await until { if case .ready = telegram.state { true } else { false } })
      try? await telegram.signOut()
      #expect(await until { telegram.state == .needsPhone && telegram.offline.isEmpty })
    }
    #expect(telegram.account == nil && telegram.songs.file(of: track.id) == nil)
  }

  @Test func aLongPauseEndsTheSyncButKeepsWhatCame() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf, mode: "flood")
    telegram.add(news)
    #expect(await until { if case .failed = telegram.activities["-1001"] { true } else { false } })
    #expect(shelf.library.playlists.first?.tracks.count == 100)
    #expect(telegram.sources[0].mark == nil)
  }

  @Test func aRefreshCanBeCancelledAndStartedAgain() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf, mode: "slow")
    telegram.add(news)
    #expect(await until { if case .syncing(let found) = telegram.activities["-1001"] { found == 100 } else { false } })
    telegram.cancelRefresh(news)
    #expect(telegram.activities.isEmpty)
    #expect(await until { shelf.library.playlists.first?.tracks.count == 100 })
    #expect(telegram.sources[0].mark == nil)
    telegram.refresh(news)
    #expect(await until { syncs(setup).count == 2 })
    #expect(telegram.activities["-1001"] != nil)
  }

  @Test func withoutASessionARefreshSaysSo() async throws {
    let setup = try TelegramSetup(), telegram = await make(setup, FakeShelf())
    telegram.add(news)
    #expect(await until { telegram.activities["-1001"] == .failed(.signedOut) })
    #expect(await until { telegram.state == .closed })
  }

  @Test func whatAFileSaysFillsTheGapsAndSurvivesARefresh() async throws {
    let setup = try TelegramSetup(signedIn: true), shelf = FakeShelf(), telegram = await make(setup, shelf)
    telegram.add(TelegramSource(chat: .init(id: "4242", title: "Saved Messages", kind: .saved, username: "")))
    #expect(await until { telegram.sources[0].lastSync != nil })
    let plain = shelf.library.playlists[0].tracks[2], known = shelf.library.playlists[0].tracks[0]
    #expect(plain.isTitleFromFileName && plain.length == nil && plain.artist.isEmpty)
    shelf.library.favourites = [plain]
    let said = JSONValue.object([
      "seconds": .number(61), "title": .string("Tagged | @MusicHub"), "artist": .string("Tag Artist (@MusicHub)"),
    ])
    telegram.learn(said, about: plain)
    telegram.learn(said, about: known)
    #expect(shelf.library.playlists[0].tracks[0] == known)
    for track in [shelf.library.playlists[0].tracks[2], shelf.library.favourites[0]] {
      #expect(track.title == "Tagged" && track.artist == "Tag Artist" && track.length == 61 && !track.isTitleFromFileName)
    }
    telegram.refresh(telegram.sources[0], inFull: true)
    #expect(await until { telegram.activities.isEmpty && syncs(setup).count == 2 })
    #expect(shelf.library.playlists[0].tracks[2].title == "Tagged")
  }
}
