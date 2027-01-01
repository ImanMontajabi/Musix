import Foundation
import MusixKit
import Testing

@testable import Musix

struct LibraryModelTests {
  private let root = URL.temporaryDirectory.appending(path: "musix-library-\(UUID().uuidString)")
  private var profile: Profile { Profile(isolatedAt: root.appending(path: "new")) }
  private var old: LegacyFolders { LegacyFolders(copyAt: root.appending(path: "old")) }

  private func writeOld(_ text: String) throws {
    try FileManager.default.createDirectory(at: old.data, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: old.data.appending(path: "library.json"))
  }

  @Test func itImportsOnceAndThenKeepsItsOwn() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeOld(#"{"localTracks":[{"id":"a","videoId":"a","title":"A"}]}"#)
    let first = LibraryModel(profile: profile, importSource: old)
    await first.open()
    #expect(first.state == .open && first.imported?.songs == 1)
    first.change { $0.songs[0].title = "Mine" }
    await first.flush()

    let second = LibraryModel(profile: profile, importSource: old)
    await second.open()
    #expect(second.imported == nil)
    #expect(second.library.songs.map(\.title) == ["Mine"])
  }

  @Test func aLibraryThatCannotBeReadIsNeverWrittenOver() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try writeOld("{}")
    let file = LibraryFile(profile: profile).url
    try FileManager.default.createDirectory(at: profile.data, withIntermediateDirectories: true)
    try Data("precious".utf8).write(to: file)
    let model = LibraryModel(profile: profile, importSource: old)
    await model.open()
    guard case .failed = model.state else {
      Issue.record("\(model.state)")
      return
    }
    model.change { $0.folders = ["/x"] }
    await model.flush()
    #expect(try String(contentsOf: file, encoding: .utf8) == "precious")
  }
}
