import Foundation
import MusixKit
import Testing

@testable import Musix

private func song(_ name: String, _ artist: String = "", path: String? = nil) -> Track {
  var track = Track(
    id: name, origin: path.map { .file(path: $0, stamp: "1") } ?? .youtube(video: name), title: name)
  track.artist = artist
  return track
}

struct TrackListTests {
  @Test func aSongThatIsThereTwiceHasTwoPlaces() {
    let entries = TrackEntry.entries(of: [song("a"), song("b"), song("a")])
    #expect(Set(entries.map(\.id)).count == 3 && entries.map(\.index) == [0, 1, 2])
    let fewer = TrackEntry.entries(of: [song("b"), song("a"), song("a")])
    #expect(Set(fewer.map(\.id)) == Set(entries.map(\.id)), "a row keeps its identity when others move")
  }

  @Test func findingTakesEveryWordAnywhere() {
    let songs = [song("Élan", "Nightwish"), song("Storytime", "Nightwish"), song("Elan", "Somebody")]
    #expect(songs.matching("nightwish elan").map(\.title) == ["Élan"])
    #expect(songs.matching("  ").count == 3)
  }
}

@MainActor
struct LibraryChangesTests {
  private let profile = Profile(isolatedAt: .temporaryDirectory.appending(path: "musix-pages-\(UUID().uuidString)"))

  private func library(_ songs: [Track], folders: [String]) async -> LibraryModel {
    let library = LibraryModel(profile: profile, importSource: nil)
    await library.open()
    library.change {
      $0.songs = songs
      $0.folders = folders
    }
    return library
  }
  private func folders(_ library: LibraryModel) -> FoldersModel {
    let bridge = HelperBridge(payload: HelperPayload(resources: profile.data), profile: profile, version: "1")
    return FoldersModel(library: library, folders: MusicFolders(bridge: bridge, profile: profile))
  }

  @Test func aFolderTakesItsSongsAlongButNotThoseOfAnother() async {
    defer { try? FileManager.default.removeItem(at: profile.data) }
    let library = await library(
      [song("a", path: "/m/a.mp3"), song("b", path: "/m/in/b.mp3"), song("c", path: "/more/c.mp3")],
      folders: ["/m", "/m/in", "/more"])
    folders(library).remove("/m")
    #expect(library.library.songs.map(\.title) == ["b", "c"] && library.library.folders == ["/m/in", "/more"])
  }

  @Test func withoutTheHelperTheLibraryStaysAsItIs() async {
    defer { try? FileManager.default.removeItem(at: profile.data) }
    let library = await library([song("a", path: "/m/a.mp3")], folders: ["/m"])
    let folders = folders(library)
    await folders.rescan()
    #expect(folders.state == .failed(HelperError.notInstalled.text) && library.library.songs.count == 1)
  }

  @Test func favouritesAreKeptNewestFirstAndOnce() async {
    defer { try? FileManager.default.removeItem(at: profile.data) }
    let library = await library([], folders: [])
    library.setFavourite(true, [song("a")])
    library.setFavourite(true, [song("b")])
    library.setFavourite(true, [song("a")])
    #expect(library.library.favourites.map(\.title) == ["a", "b"] && library.favouriteIDs == ["a", "b"])
    library.setFavourite(false, [song("a")])
    #expect(library.favouriteIDs == ["b"])
  }
}

@MainActor
struct PageModelTests {
  @Test func aPageThatFailedCanBeTriedAgain() async {
    let tries = Counter()
    let model = PageModel(item: CatalogueItem(id: "a", kind: .album, title: "A")) { _ in
      if await tries.next() == 1 { throw HelperError.timedOut }
      return Catalogue.Page(title: "A", sections: [])
    }
    await model.load()
    #expect(model.state == .failed(HelperError.timedOut.text))
    await model.load()
    await model.load()
    #expect(model.state == .shown(Catalogue.Page(title: "A", sections: [])))
    #expect(await tries.count == 2, "a page that is there is not fetched again")
  }

  private actor Counter {
    private(set) var count = 0
    func next() -> Int {
      count += 1
      return count
    }
  }
}
