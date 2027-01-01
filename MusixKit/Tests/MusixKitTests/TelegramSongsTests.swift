import Foundation
import Synchronization
import Testing

@testable import MusixKit

extension TelegramSongs {
  fileprivate init(
    _ setup: TelegramSetup, _ link: TelegramLink, mostSongs: Int = 12, free: (@Sendable () -> Int64)? = nil
  ) {
    self.init(
      link: link, art: TelegramArt(link: link, profile: setup.profile), profile: setup.profile, mostSongs: mostSongs,
      free: free)
  }
}

/// What the songs have said so far.
private final class Heard: Sendable {
  private struct Said {
    var offline: [Track.ID: TelegramSongs.Offline] = [:]
    var notices: [TelegramSongs.Notice] = []
    var arrived: [String] = []
  }
  private let said = Mutex(Said())
  init(_ songs: TelegramSongs) {
    Task { [weak self] in
      for await event in songs.events {
        self?.said.withLock { said in
          switch event {
          case .offline(let states): said.offline = states
          case .notice(let notice): said.notices.append(notice)
          case .arrived(let track, _): said.arrived.append(track.id)
          }
        }
      }
    }
  }
  var offline: [Track.ID: TelegramSongs.Offline] { said.withLock { $0.offline } }
  var notices: [TelegramSongs.Notice] { said.withLock { $0.notices } }
  var arrived: [String] { said.withLock { $0.arrived } }
}

private func until(_ condition: () async -> Bool) async -> Bool {
  for _ in 0..<2000 {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}

private func song(_ message: Int) -> Track {
  var track = Track(
    id: Track.telegramID(account: "4242", chat: "-1001", message: "\(message)"),
    origin: .telegram(chat: "-1001", message: "\(message)"), title: "Song \(message)")
  track.length = message == 1004 ? 96 : 1
  return track
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct TelegramSongsTests {
  private func fetches(_ setup: TelegramSetup) -> [String] {
    ((try? String(contentsOf: setup.folder.appending(path: "fetches.log"), encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }
  private func names(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
  }
  private func cache(_ setup: TelegramSetup) -> URL { setup.profile.cache.appending(path: "telegram-audio") }
  private func kept(_ setup: TelegramSetup) -> URL { setup.profile.data.appending(path: "telegram-offline") }

  @Test func aSongPlaysBeforeItIsWholeAndThenIsAFile() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    let track = song(1004)
    guard case .stream(let stream) = try await songs.song(track) else { return #expect(Bool(false), "not streamed") }
    #expect(songs.file(of: track.id) == nil)
    #expect(stream.length == 96)
    #expect(try await songs.song(track) == .stream(stream))
    #expect(await until { stream.portion == 1 && songs.file(of: track.id) != nil })
    #expect(try await songs.song(track) == .file(#require(songs.file(of: track.id))))
    #expect(fetches(setup) == ["1004"])
  }

  @Test func skippingAwayEndsTheDownloadAndLeavesNothing() async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link()
    let songs = TelegramSongs(setup, link)
    do {
      guard case .stream = try await songs.song(song(1004)) else { return #expect(Bool(false), "not streamed") }
    }
    #expect(await until { names(cache(setup)).filter { $0 != "streams" }.isEmpty })
    #expect(await link.reaches { $0 == .closed })
    #expect(names(cache(setup).appending(path: "streams")).isEmpty)
  }

  @Test func oneThatCannotBeStreamedIsPlayedWhenItIsWhole() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    let source = try await songs.song(song(1002))
    #expect(source == .file(try #require(songs.file(of: song(1002).id))))
  }

  @Test func oneThatCannotBeHadSaysWhy() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    await #expect(throws: TelegramError.gone("This song is no longer in the chat.")) { _ = try await songs.song(song(9999)) }
    await #expect(throws: TelegramError.failed("This file is 300 MB; Musix plays Telegram songs up to 200 MB.")) {
      _ = try await songs.song(song(8888))
    }
    let out = try TelegramSetup()
    await #expect(throws: TelegramError.signedOut) {
      _ = try await TelegramSongs(out, out.link()).song(song(1002))
    }
  }

  @Test func aCancelledWaitEndsTheDownload() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    let wait = Task { try await songs.song(song(1001)) }
    #expect(await until { fetches(setup) == ["1001"] })
    wait.cancel()
    await #expect(throws: (any Error).self) { _ = try await wait.value }
    #expect(await until { names(cache(setup)).filter { $0 != "streams" }.isEmpty })
  }

  @Test func theCacheKeepsTheLastOnes() async throws {
    let setup = try TelegramSetup(signedIn: true)
    let songs = TelegramSongs(setup, setup.link(), mostSongs: 2)
    for message in [1000, 1002, 1003] { _ = try await songs.song(song(message)) }
    #expect(songs.file(of: song(1000).id) == nil)
    #expect(songs.file(of: song(1002).id) != nil && songs.file(of: song(1003).id) != nil)
  }

  @Test func keptSongsComeDownOneByOneAndOutliveTheCache() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    let heard = Heard(songs), tracks = [1000, 1002, 1003].map(song)
    // This one is in the cache already, and is not fetched again.
    _ = try await songs.song(tracks[0])
    await songs.keep(tracks, account: "4242")
    #expect(await until { heard.offline.values.filter { $0 == .downloading }.count <= 1 && heard.offline.values.allSatisfy { $0 == .ready } && heard.offline.count == 3 })
    #expect(fetches(setup).sorted() == ["1000", "1002", "1003"])
    await songs.clearCache()
    #expect(names(kept(setup)).count == 3)
    for track in tracks { #expect(songs.file(of: track.id) != nil) }
    let again = TelegramSongs(setup, setup.link())
    await again.load()
    #expect(await again.keeping.values.allSatisfy { $0 == .ready })
    await songs.stopKeeping([tracks[0].id])
    #expect(songs.file(of: tracks[0].id) == nil)
    await songs.forget(chat: "-1001")
    #expect(names(kept(setup)).isEmpty)
    #expect(await songs.keeping.isEmpty)
  }

  @Test func aKeptSongCanBePlayedWhileItComesAndSkippingItDoesNotStopIt() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    await songs.keep([song(1004)], account: "4242")
    do {
      guard case .stream = try await songs.song(song(1004)) else { return #expect(Bool(false), "not streamed") }
    }
    #expect(await until { await songs.keeping.values.first == .ready })
    #expect(fetches(setup) == ["1004"])
    #expect(names(kept(setup)).count == 1)
  }

  @Test func aSongTheListenerLetsGoOfIsStillKeptWhenAskedTo() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    do {
      let playing = try await songs.song(song(1004))
      await songs.keep([song(1004)], account: "4242")
      #expect(await songs.keeping.values.first == .queued)
      withExtendedLifetime(playing) {}
    }
    #expect(await until { await songs.keeping.values.first == .ready })
  }

  @Test func aDeletedSongIsLetGoOfAndAnotherFailureIsTriedAgain() async throws {
    let setup = try TelegramSetup(signedIn: true), songs = TelegramSongs(setup, setup.link())
    let heard = Heard(songs)
    await songs.keep([song(9999)], account: "4242")
    #expect(await until { heard.notices == [.gone(title: "Song 9999")] && heard.offline.isEmpty })
    await songs.keep([song(8888)], account: "4242")
    #expect(await until { heard.offline.values.first == .failed })
    await songs.retryFailed()
    #expect(await until { fetches(setup) == ["9999", "8888", "8888"] })
  }

  @Test func aFullDiskKeepsNothingAndSaysSo() async throws {
    let setup = try TelegramSetup(signedIn: true)
    let songs = TelegramSongs(setup, setup.link(), free: { 1000 }), heard = Heard(songs)
    await songs.keep([song(1000)], account: "4242")
    #expect(await until { heard.notices == [.diskFull] })
    #expect(await songs.keeping.isEmpty && fetches(setup).isEmpty)
  }

  @Test func whatWasLeftUndoneIsTakenUp() async throws {
    let setup = try TelegramSetup(signedIn: true), track = song(1002)
    let row: JSONValue = .object([
      "id": .string(track.id), "source": .string("telegram"), "remoteId": .string("-1001:1002"), "title": .string("Old"),
    ])
    TelegramFiles(folder: setup.folder).write([track.id: row], "offline.json")
    let songs = TelegramSongs(setup, setup.link()), heard = Heard(songs)
    await songs.load()
    await songs.resume()
    #expect(await until { heard.offline == [track.id: .ready] })
    #expect(heard.arrived == [track.id])
  }
}
