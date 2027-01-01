import Foundation
import Testing

@testable import MusixKit

private func tracks(_ names: String) -> [Track] {
  names.map { Track(id: "\($0)", origin: .youtube(video: "\($0)"), title: "\($0)") }
}
extension PlayQueue {
  fileprivate var names: String { tracks.map(\.title).joined() }
}

struct PlayQueueTests {
  private func queue(_ names: String, at index: Int = 0) -> PlayQueue {
    var queue = PlayQueue()
    queue.replace(with: tracks(names), at: index)
    return queue
  }

  @Test func itGoesThroughTheListAndStops() {
    var queue = queue("abc", at: 1)
    #expect(queue.following == 2 && queue.previousIndex == 0)
    queue.select(2)
    #expect(queue.following == nil && queue.nextIndex == nil)
    queue.repeats = .all
    #expect(queue.following == 0)
    queue.repeats = .one
    #expect(queue.following == 2 && queue.nextIndex == nil, "the Next button leaves a repeated song")
  }

  @Test func shufflingPlaysEverySongOnceAndRemembersTheWayBack() {
    var queue = queue("abcdefgh", at: 3)
    queue.setShuffled(true)
    #expect(queue.names == "abcdefgh" && queue.current?.title == "d")
    var heard = [3]
    while let next = queue.nextIndex {
      queue.select(next)
      heard.append(next)
    }
    #expect(heard.sorted() == Array(0..<8))
    #expect(queue.previousIndex == heard[6])
    queue.setShuffled(false)
    #expect(queue.index == heard[7] && queue.previousIndex == (heard[7] == 0 ? nil : heard[7] - 1))
  }

  @Test(arguments: [false, true]) func playNextComesNext(shuffled: Bool) {
    var queue = queue("abcd", at: 1)
    queue.setShuffled(shuffled)
    queue.insertNext(tracks("xy"))
    #expect(queue.names == "abxycd" && queue.current?.title == "b")
    #expect(queue.nextIndex == 2)
    queue.select(2)
    #expect(queue.nextIndex == 3)
  }

  @Test func removingKeepsTheCurrentSong() {
    var queue = queue("abcd", at: 2)
    queue.remove(at: 0)
    #expect(queue.names == "bcd" && queue.current?.title == "c")
    queue.remove(at: 1)
    #expect(queue.current?.title == "d", "the song behind it takes its place")
    queue.remove(at: 1)
    #expect(queue.current?.title == "b")
    queue.remove(at: 0)
    #expect(queue.current == nil && queue.following == nil)
    queue.append(tracks("z"))
    #expect(queue.current?.title == "z")
  }

  @Test(arguments: 0..<20) func aShuffledQueueStaysWholeWhateverIsDoneToIt(seed: Int) {
    var queue = queue("abcdef", at: seed % 6)
    queue.setShuffled(true)
    queue.append(tracks("gh"))
    queue.remove(at: (seed * 7) % 8)
    queue.insertNext(tracks("x"))
    queue.remove(at: (seed * 5) % 8)
    var heard = Set<Int>()
    queue.repeats = .all
    for _ in queue.tracks.indices {
      heard.insert(queue.index!)
      queue.select(queue.nextIndex!)
    }
    #expect(heard == Set(0..<7))
  }
}

struct SettingsTests {
  private let profile = Profile(isolatedAt: .temporaryDirectory.appending(path: "musix-settings-\(UUID().uuidString)"))
  private func write(_ data: Data, _ name: String) throws {
    let url = profile.data.appending(path: name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }
  private func clean() { try? FileManager.default.removeItem(at: profile.data) }

  @Test func theyComeFrom019OnceAndAreThenTheirOwn() throws {
    defer { clean() }
    let old: [String: Any] = ["volume": 0.4, "crossfadeSeconds": 6, "repeat": 1, "shuffle": true, "pauseOnDisconnect": true]
    try write(PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0), "imported/settings.plist")
    let file = SettingsFile(profile: profile)
    var settings = file.load()
    #expect(settings.volume == 0.4 && settings.crossfade == 6 && settings.repeats == .all)
    #expect(settings.isShuffled && settings.pausesWhenOutputIsLost)
    settings.volume = 0.7
    try file.save(settings)
    #expect(file.load() == settings)
  }

  @Test func anUnusableValueCostsOnlyItself() throws {
    defer { clean() }
    try write(Data(#"{"volume":"loud","crossfade":99,"repeats":"sideways","isShuffled":true}"#.utf8), "settings.json")
    let settings = SettingsFile(profile: profile).load()
    #expect(settings.volume == 1 && settings.crossfade == 12 && settings.repeats == .off && settings.isShuffled)
  }
}

struct RecordedPlayTests {
  @Test func aSongIsInTheHistoryOnceAndAmongThePlaysEachTime() {
    var library = Library()
    let songs = tracks("ab")
    for (second, song) in [songs[0], songs[1], songs[0]].enumerated() {
      library.recordPlay(of: song, at: Date(timeIntervalSince1970: Double(second)))
    }
    #expect(library.history.map(\.title) == ["a", "b"] && library.plays.map(\.title) == ["a", "b", "a"])
    #expect(library.lastPlayed["a"] == Date(timeIntervalSince1970: 2))
  }
}
