import Foundation
import Testing

@testable import MusixKit

/// Stands in for YouTube: counts what is asked, and can be made to wait.
private actor FakeSource {
  private(set) var asked: [String] = []
  private(set) var stopped = 0
  var isHeld = false
  func hold(_ held: Bool) { isHeld = held }

  func fetch(_ video: String, into folder: URL) async throws -> URL {
    asked.append(video)
    while isHeld {
      do { try await Task.sleep(for: .milliseconds(5)) } catch {
        stopped += 1
        throw error
      }
    }
    if video == "refused" { throw HelperError.failed("HTTP Error 403: Forbidden") }
    let file = folder.appending(path: "\(video).m4a")
    try Data(repeating: 1, count: 1000).write(to: file)
    return file
  }
}

private final class Setup: Sendable {
  let folder = URL.temporaryDirectory.appending(path: "musix-store-\(UUID().uuidString)", directoryHint: .isDirectory)
  let source = FakeSource()
  deinit { try? FileManager.default.removeItem(at: folder) }

  func store(mostSongs: Int = 40, mostBytes: Int = 1 << 30) -> SongStore {
    SongStore(folder: folder, mostSongs: mostSongs, mostBytes: mostBytes) { [source] in
      try await source.fetch($0, into: $1)
    }
  }
  func until(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<400 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return false
  }
}

struct SongStoreTests {
  @Test func aSongIsFetchedOnce() async throws {
    let setup = Setup(), store = setup.store()
    #expect(store.cached("a") == nil)
    let file = try await store.song("a")
    #expect(store.cached("a").map { .file($0) } == file)
    _ = try await store.song("a")
    _ = try await setup.store().song("a")
    #expect(await setup.source.asked == ["a"])
  }

  @Test func twoWhoWantTheSameSongShareOneDownload() async throws {
    let setup = Setup(), store = setup.store()
    await setup.source.hold(true)
    async let one = store.song("a")
    async let two = store.song("a")
    #expect(await setup.until { await setup.source.asked == ["a"] })
    await setup.source.hold(false)
    #expect(try await one == two)
    #expect(await setup.source.asked == ["a"])
  }

  @Test func skippingAwayStopsTheDownloadAndComingBackStartsAnother() async throws {
    let setup = Setup(), store = setup.store()
    await setup.source.hold(true)
    let first = Task { try await store.song("a") }
    #expect(await setup.until { await setup.source.asked.count == 1 })
    first.cancel()
    let second = Task { try await store.song("a") }
    await #expect(throws: (any Error).self) { try await first.value }
    await setup.source.hold(false)
    _ = try await second.value
    #expect(store.cached("a") != nil)
  }

  @Test func oneWhoLeavesDoesNotTakeTheDownloadAlong() async throws {
    let setup = Setup(), store = setup.store()
    await setup.source.hold(true)
    let first = Task { try await store.song("a") }, second = Task { try await store.song("a") }
    #expect(await setup.until { await setup.source.asked.count == 1 })
    try await Task.sleep(for: .milliseconds(50))
    first.cancel()
    try await Task.sleep(for: .milliseconds(50))
    #expect(await setup.source.stopped == 0)
    await setup.source.hold(false)
    _ = try await second.value
  }

  @Test func aRefusalIsPassedOnAndNotRemembered() async throws {
    let setup = Setup(), store = setup.store()
    for _ in 0..<2 {
      await #expect(throws: HelperError.failed("HTTP Error 403: Forbidden")) { try await store.song("refused") }
    }
    #expect(await setup.source.asked.count == 2)
    let partial = setup.folder.appending(path: "partial").path
    #expect(try FileManager.default.contentsOfDirectory(atPath: partial).isEmpty)
  }

  @Test(arguments: [(3, 1 << 30), (40, 3500)]) func theOldestGo(songs: Int, bytes: Int) async throws {
    let setup = Setup(), store = setup.store(mostSongs: songs, mostBytes: bytes)
    for name in ["a", "b", "c"] {
      _ = try await store.song(name)
      try await Task.sleep(for: .milliseconds(15))
    }
    _ = try await store.song("a")
    try await Task.sleep(for: .milliseconds(15))
    _ = try await store.song("d")
    #expect(store.cached("b") == nil, "the one not played for longest")
    #expect(["a", "c", "d"].allSatisfy { store.cached($0) != nil })
  }
}

struct ShelvesTests {
  private func track(_ title: String, _ artist: String, _ album: String, number: Int? = nil, by albumArtist: String? = nil)
    -> Track
  {
    var track = Track(id: title, origin: .file(path: "/\(title)", stamp: ""), title: title)
    track.artist = artist
    track.album = album
    track.trackNumber = number
    track.albumArtist = albumArtist
    return track
  }

  @Test func songsAreGroupedAndInOrder() {
    let shelves = Shelves(of: [
      track("b", "One", "Hits", number: 10), track("a", "one", "Hits", number: 2, by: "One"),
      track("c", "Two", "Hits"), track("d", "Three", "Mix", by: "Various"), track("e", "Four", "Mix", by: "Various"),
      track("f", "", ""),
    ])
    #expect(shelves.albums.map(\.title) == ["Hits", "Hits", "Mix"])
    #expect(shelves.albums.map(\.artist) == ["One", "Two", "Various"])
    #expect(shelves.albums[0].tracks.map(\.title) == ["a", "b"])
    #expect(shelves.artists.map(\.name) == ["Four", "One", "Three", "Two"])
    #expect(shelves.artists[1].tracks.count == 2)
  }
}

/// The same store with a server behind it.
struct StreamStoreTests {
  private let setup = Setup()

  private func store(_ server: SongServer) -> SongStore {
    SongStore(
      folder: setup.folder, session: URLSession(configuration: .ephemeral), address: { _, _ in server.address() },
      fetch: { [source = setup.source] in try await source.fetch($0, into: $1) })
  }

  @Test func aStreamIsSharedAndKeptOnceItIsWhole() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.heldFrom = 40_000 }
    let store = store(server)
    async let one = store.song("a")
    async let two = store.song("a")
    let (first, second) = (try await one, try await two)
    guard case .stream = first else { return #expect(Bool(false), "\(first)") }
    #expect(first == second)
    #expect(try await store.song("a") == first, "also by one who comes later")
    #expect(store.cached("a") == nil)
    server.change { $0.heldFrom = .max }
    #expect(await setup.until { store.cached("a") != nil })
    let file = try #require(store.cached("a"))
    #expect(try Data(contentsOf: file) == Fixture.data("fragments.m4a"))
    #expect(try await store.song("a") == .file(file))
    #expect(await setup.source.asked.isEmpty)
  }

  @Test func aStreamNobodyPlaysAnyMoreLeavesNothingBehind() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) { $0.heldFrom = 40_000 }
    let store = store(server)
    _ = try await store.song("a")
    let partial = setup.folder.appending(path: "partial").path
    #expect(await setup.until { (try? FileManager.default.contentsOfDirectory(atPath: partial).isEmpty) ?? false })
    #expect(store.cached("a") == nil)
  }

  @Test func whatCannotBeStreamedIsFetchedWhole() async throws {
    let server = try await SongServer(Fixture.data("fragments.m4a")) {
      $0.knowsRanges = false
      $0.tellsSize = false
    }
    let store = store(server), song = try await store.song("a")
    #expect(song == .file(try #require(store.cached("a"))))
    #expect(await setup.source.asked == ["a"])
  }
}
