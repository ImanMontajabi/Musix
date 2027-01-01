import Foundation
import Testing

@testable import MusixKit

/// A home folder of its own for every test, so none of them depends on, or touches, the real one.
final class LaunchTests {
  let scratch: URL
  let folders: UserFolders

  init() throws {
    scratch = URL.temporaryDirectory.appending(path: "musix-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let library = scratch.appending(path: "Home/Library", directoryHint: .isDirectory)
    folders = UserFolders(
      applicationSupport: library.appending(path: "Application Support", directoryHint: .isDirectory),
      caches: library.appending(path: "Caches", directoryHint: .isDirectory),
      preferences: library.appending(path: "Preferences", directoryHint: .isDirectory))
    for folder in [folders.applicationSupport, folders.caches, folders.preferences] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  deinit { try? FileManager.default.removeItem(at: scratch) }

  private func launch(
    _ profile: String?, arguments: [String] = [], importing: String? = nil, needsProfile: Bool = false
  ) throws -> Launch {
    var environment: [String: String] = [:]
    environment["MUSIX_PROFILE"] = profile
    environment["MUSIX_IMPORT_FROM"] = importing
    return try Launch(
      arguments: ["Musix"] + arguments, environment: environment, needsProfile: needsProfile, folders: folders)
  }

  private func isRefused(_ path: String) -> Bool {
    do {
      _ = try launch(path)
      return false
    } catch { return true }
  }

  @Test func withoutAProfileItUsesItsOwnFolderAndNotThatOf019() throws {
    let profile = try launch(nil).profile
    #expect(!profile.isIsolated)
    #expect(profile.data.path(percentEncoded: false).hasSuffix("/Application Support/Musix/"))
    #expect(profile.cache.path(percentEncoded: false).hasSuffix("/Caches/Musix/"))
  }

  @Test func aProfileHoldsEverything() throws {
    let root = scratch.appending(path: "profile", directoryHint: .isDirectory)
    let profile = try launch(root.path(percentEncoded: false)).profile
    #expect(profile.isIsolated)
    #expect(profile.data == root.appending(path: "data", directoryHint: .isDirectory))
    #expect(profile.cache == root.appending(path: "cache", directoryHint: .isDirectory))
  }

  @Test func resolvingAProfileCreatesNothing() throws {
    let root = scratch.appending(path: "untouched", directoryHint: .isDirectory)
    _ = try launch(root.path(percentEncoded: false))
    #expect(!FileManager.default.fileExists(atPath: root.path(percentEncoded: false)))
  }

  @Test func testRunsRefuseToStartWithoutAProfile() {
    #expect(throws: Launch.Refusal.needsProfile) { try launch(nil, needsProfile: true) }
    #expect(throws: Launch.Refusal.needsProfile) { try launch(nil, arguments: ["--smoke-test"]) }
    #expect(throws: Launch.Refusal.needsProfile) { try launch("", needsProfile: true) }
  }

  @Test(arguments: [
    "Application Support/Musix", "Application Support/Musix/inside", "Application Support/Sung",
    "Application Support/Sung/sung", "Application Support", "Caches/Musix", "Caches/Sung/sung", "Preferences",
    "Preferences/inside", "", "..", "Application Support/other/../Sung", "application support/SUNG/sung",
  ])
  func aProfileThatReachesARealLibraryIsRefused(path: String) {
    #expect(isRefused(scratch.appending(path: "Home/Library/\(path)").path(percentEncoded: false)))
  }

  @Test(arguments: ["Application Support/Musixx", "Application Support/Other", "Caches/Sung2", "../elsewhere"])
  func aNeighbourOfARealLibraryIsFine(path: String) {
    #expect(!isRefused(scratch.appending(path: "Home/Library/\(path)").path(percentEncoded: false)))
  }

  @Test func aLinkToARealLibraryIsRefused() throws {
    let real = folders.applicationSupport.appending(path: "Sung", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    let link = scratch.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    #expect(isRefused(link.path(percentEncoded: false)))
    #expect(isRefused(link.appending(path: "deeper/still").path(percentEncoded: false)))
  }

  /// The data volume shows the same folders under a second name that no link gives away.
  @Test func theDataVolumesOtherNameIsRefused() throws {
    let real = folders.applicationSupport.appending(path: "Sung", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    let canonical = try #require(realpath(real.path(percentEncoded: false), nil))
    defer { free(canonical) }
    let other = "/System/Volumes/Data" + String(cString: canonical)
    try #require(FileManager.default.fileExists(atPath: other))
    #expect(isRefused(other))
    #expect(isRefused(other + "/inside"))
  }

  @Test func anIsolatedRunImportsOnlyWhatItIsTold() throws {
    #expect(try launch("/tmp/p").importSource == nil)
    #expect(try launch("/tmp/p", importing: "/tmp/copy").importSource?.data.path() == "/tmp/copy/data/")
    #expect(try launch("/tmp/p", importing: "0.19").importSource?.data.path().hasSuffix("/Sung/sung/") == true)
    #expect(try launch(nil).importSource != nil)
  }

  @Test func theSmokeTestIsAskedForByItsFlag() throws {
    let root = scratch.appending(path: "profile").path(percentEncoded: false)
    #expect(try launch(root, arguments: ["--smoke-test"]).isSmokeTest)
    #expect(try !launch(root).isSmokeTest)
    #expect(try launch(root, arguments: ["--smoke-test", "--smoke-search=two words"]).smokeSearch == "two words")
    #expect(try launch(root, arguments: ["--smoke-search="]).smokeSearch == nil)
  }

  @Test(arguments: [("820x480", CGSize(width: 820, height: 480)), ("820", nil), ("ax480", nil), ("", nil)])
  func aWindowSizeIsTwoNumbers(text: String, size: CGSize?) throws {
    let launch = try Launch(
      arguments: ["Musix", "--window=\(text)"], environment: ["MUSIX_PROFILE": "/nowhere/musix"], needsProfile: true)
    #expect(launch.windowSize == size)
  }
}
