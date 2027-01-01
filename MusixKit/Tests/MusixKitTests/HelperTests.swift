import Foundation
import Testing

@testable import MusixKit

/// A payload whose "Python" is a shell script, so these run without the real one and without the network.
private final class FakePayload: Sendable {
  let root = URL.temporaryDirectory.appending(path: "musix-helper-\(UUID().uuidString)", directoryHint: .isDirectory)
  var resources: URL { root.appending(path: "Resources", directoryHint: .isDirectory) }
  var profile: Profile { Profile(isolatedAt: root.appending(path: "profile", directoryHint: .isDirectory)) }
  var payload: HelperPayload { HelperPayload(resources: resources) }
  var installed: URL { profile.data.appending(path: "runtime", directoryHint: .isDirectory) }

  init(python: String, identity: String = "one") throws {
    try write(python: python, identity: identity)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func write(python: String, identity: String) throws {
    let bin = payload.runtime.appending(path: "bin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let file = bin.appending(path: "python3")
    try Data("#!/bin/sh\n\(python)\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path(percentEncoded: false))
    try Data(identity.utf8).write(to: payload.runtime.appending(path: ".musix-payload"))
  }

  func bridge(_ network: NetworkSettings = .system) -> HelperBridge {
    HelperBridge(payload: payload, profile: profile, version: "1.2.3", network: network)
  }
  func runtime() -> PythonRuntime { PythonRuntime(payload: payload, data: profile.data) }
  func installedScript() throws -> String {
    try String(contentsOf: installed.appending(path: "bin/python3"), encoding: .utf8)
  }
}

private struct Echo: Encodable { var op = "echo" }
private struct Said: Decodable { let said: String }

struct HelperBridgeTests {
  @Test func aRequestGoesInAndItsAnswerComesBack() async throws {
    // Answers with the script it was given and the request it read, quotes removed.
    let fake = try FakePayload(python: #"printf '{"ok":true,"said":"%s %s"}' "${1##*/}" "$(cat | tr -d '"')""#)
    let reply: Said = try await fake.bridge().ask(Echo())
    #expect(reply.said == "catalog.py {op:echo}")
  }

  @Test func theHelpersOwnErrorIsPassedOn() async throws {
    let fake = try FakePayload(python: #"echo '{"ok":false,"error":"This song is unavailable"}'; exit 1"#)
    await #expect(throws: HelperError.failed("This song is unavailable")) {
      let _: Said = try await fake.bridge().ask(Echo())
    }
  }

  @Test(arguments: ["exit 1", "echo nonsense", #"echo '{"ok":true}'"#, "echo Traceback >&2; kill -9 $$"])
  func anAnswerThatCannotBeReadIsNoReply(python: String) async throws {
    let fake = try FakePayload(python: python)
    await #expect(throws: HelperError.noReply) { let _: Said = try await fake.bridge().ask(Echo()) }
  }

  @Test func aSlowHelperTimesOut() async throws {
    let fake = try FakePayload(python: "sleep 30")
    await #expect(throws: HelperError.timedOut) {
      let _: Said = try await fake.bridge().ask(Echo(), timeout: .milliseconds(300))
    }
  }

  @Test func aBuildWithoutHelpersSaysSo() async throws {
    let empty = HelperBridge(
      payload: HelperPayload(resources: URL(filePath: "/nowhere")),
      profile: Profile(isolatedAt: URL(filePath: "/nowhere")), version: "1")
    await #expect(throws: HelperError.notInstalled) { let _: Said = try await empty.ask(Echo()) }
  }

  @Test func theNetworkSettingsReachTheHelperAndCanChange() async throws {
    let fake = try FakePayload(python: #"printf '{"ok":true,"said":"%s|%s"}' "$HTTPS_PROXY" "$NO_PROXY""#)
    let bridge = fake.bridge()
    #expect(try await bridge.ask(Echo(), as: Said.self).said == "|")
    await bridge.use(NetworkSettings(proxy: .init(kind: .http, host: "proxy.example", port: 3128)))
    #expect(try await bridge.ask(Echo(), as: Said.self).said == "http://proxy.example:3128|127.0.0.1,localhost,::1")
  }

  @Test(.timeLimit(.minutes(1))) func aHelperThatStaysUpIsEndedWhenTheNetworkChanges() async throws {
    let fake = try FakePayload(python: #"echo "${1##*/} $EXTRA"; while read -r line; do echo "$line"; done"#)
    let bridge = fake.bridge()
    try await bridge.converse(with: "telegram.py", environment: ["EXTRA": "x"]) { child in
      var lines = child.lines.makeAsyncIterator()
      #expect(await lines.next() == Data("telegram.py x".utf8))
      child.send(Data("still here".utf8))
      #expect(await lines.next() == Data("still here".utf8))
      await bridge.use(NetworkSettings(proxy: .init(kind: .http, host: "proxy.example", port: 3128)))
      #expect(await lines.next() == nil)
    }
  }

  @Test func theEnvironmentInheritsNothing() async throws {
    setenv("MUSIX_TEST_LEAK", "leaked", 1)
    let fake = try FakePayload(python: #"printf '{"ok":true,"said":"%s|%s|%s"}' "$MUSIX_TEST_LEAK" "$PATH" "$MUSIX_VERSION""#)
    #expect(try await fake.bridge().ask(Echo(), as: Said.self).said == "|/usr/bin:/bin:/usr/sbin:/sbin|1.2.3")
  }
}

struct PythonRuntimeTests {
  /// Stands in for Python, pip and the packages: the version is a file, and installing writes a new one.
  private static let python = """
    here="${0%/bin/python3}"
    case "$*" in
      *"pip install"*) [ -z "$FAIL_PIP" ] || { echo broken > "$here/version"; exit 1; }; echo "${NEW:-2}" > "$here/version" ;;
      *) [ "$(cat "$here/version" 2>/dev/null)" != broken ] || exit 1; cat "$here/version" 2>/dev/null || echo 1 ;;
    esac
    """

  private func version(_ runtime: PythonRuntime) async throws -> String {
    try await runtime.withPython { python in
      let result = try await ChildProcess.run(python, environment: [:], timeout: .seconds(20))
      return String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
  }

  @Test func untilItIsCopiedTheBundlesOwnIsUsed() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime()
    let before = try await runtime.withPython { $0 }
    #expect(before == HelperPayload.python(in: fake.payload.runtime))
    await runtime.seed()
    let after = try await runtime.withPython { $0 }
    #expect(after == HelperPayload.python(in: fake.installed))
  }

  @Test func aNewVersionOfTheAppReplacesTheCopy() async throws {
    let fake = try FakePayload(python: "echo old", identity: "one")
    await fake.runtime().seed()
    try fake.write(python: "echo new", identity: "two")
    await fake.runtime().seed()
    #expect(try fake.installedScript().contains("echo new"))
  }

  @Test func seedingAgainKeepsAnUpdate() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime()
    await runtime.seed()
    #expect(await runtime.update(environment: [:]) == .updated)
    await fake.runtime().seed()
    #expect(try await version(runtime) == "2")
  }

  @Test func anUpdateNeverTouchesTheBundle() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime()
    await runtime.seed()
    await runtime.update(environment: [:])
    let version = fake.payload.runtime.appending(path: "version").path(percentEncoded: false)
    #expect(!FileManager.default.fileExists(atPath: version))
  }

  @Test func aFailedUpdateChangesNothing() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime()
    await runtime.seed()
    #expect(await runtime.update(environment: ["FAIL_PIP": "1"]) == .failed)
    #expect(try await version(runtime) == "1")
  }

  @Test func anUpdateThatInstallsSomethingBrokenIsDropped() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime()
    await runtime.seed()
    #expect(await runtime.update(environment: ["NEW": "broken"]) == .failed)
    #expect(try await version(runtime) == "1")
  }

  @Test func itUpdatesOnceADayUnlessAskedTo() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime(), now = Date.now
    await runtime.seed()
    #expect(await runtime.update(environment: [:], now: now) == .updated)
    #expect(await runtime.update(environment: ["NEW": "3"], now: now + 3600) == .skipped)
    #expect(await runtime.update(environment: [:], force: true, now: now + 3600) == .alreadyCurrent)
    #expect(await runtime.update(environment: ["NEW": "3"], now: now + 90_000 + 3600) == .updated)
  }

  /// Replacing the folder under a running helper once cost it its certificates.
  @Test func theSwapWaitsForARunningHelperAndNewOnesUseTheBundle() async throws {
    let fake = try FakePayload(python: Self.python)
    let runtime = fake.runtime()
    await runtime.seed()
    let (release, hold) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let helper = Task {
      try await runtime.withPython { python in
        start.finish()
        for await _ in release {}
        return FileManager.default.fileExists(atPath: python.path(percentEncoded: false))
      }
    }
    for await _ in started {}
    let update = Task { await runtime.update(environment: [:]) }
    // The update is ready to swap once new work is sent to the bundle.
    var python = try await runtime.withPython { $0 }
    for _ in 0..<500 where python == HelperPayload.python(in: fake.installed) {
      try await Task.sleep(for: .milliseconds(10))
      python = try await runtime.withPython { $0 }
    }
    #expect(python == HelperPayload.python(in: fake.payload.runtime))
    #expect(try !fake.installedVersionExists())
    hold.finish()
    #expect(try await helper.value)
    #expect(await update.value == .updated)
    #expect(try await version(runtime) == "2")
  }
}

extension FakePayload {
  fileprivate func installedVersionExists() throws -> Bool {
    FileManager.default.fileExists(atPath: installed.appending(path: "version").path(percentEncoded: false))
  }
}

struct CatalogueTests {
  @Test func aSearchIsAskedForAndRead() async throws {
    let fake = try FakePayload(
      python: #"""
        request="$(cat)"
        case "$request" in *'"query":"feather"'*'"op":"search"'*|*'"op":"search"'*'"query":"feather"'*) ;; *) echo '{"ok":false,"error":"wrong request"}'; exit 1;; esac
        cat <<'JSON'
        {"ok":true,"items":[
          {"id":"0_M2JX-Olv8","videoId":"0_M2JX-Olv8","browseId":"","kind":"song","title":"Feather","artist":"Nujabes","artistId":"UC1","album":"Modal Soul","albumId":null,"art":"https://example.com/a.jpg","duration":"2:56","seconds":176,"explicit":false,"available":true},
          {"kind":"song","title":"no id"}, null, 7,
          {"id":"MPRE1","kind":"album","title":"Modal Soul","videoId":"","browseId":"MPRE1","seconds":0,"duration":"","artistId":""},
          {"id":"x","kind":"podcast","title":"Something new","duration":"1:02:03"}]}
        JSON
        """#)
    let items = try await Catalogue(bridge: fake.bridge()).search("feather", for: .songs)
    #expect(items.map(\.id) == ["0_M2JX-Olv8", "MPRE1", "x"])
    #expect(items[0].duration == .seconds(176))
    #expect(items[0].artwork == URL(string: "https://example.com/a.jpg"))
    #expect(items[0].albumID == nil)
    #expect(items[1].videoID == nil && items[1].browseID == "MPRE1" && items[1].duration == nil)
    #expect(items[2].kind == .other && items[2].duration == .seconds(3723))
  }

  @Test(arguments: ["", "abc", "3", "1:xx", "1:2:3:4", "-1:00"])
  func aDurationThatIsNotOneIsNone(text: String) { #expect(CatalogueItem.duration(text) == nil) }
}

struct CataloguePageTests {
  private func page(_ reply: String, _ kind: CatalogueItem.Kind) async throws -> Catalogue.Page? {
    let fake = try FakePayload(python: "cat > /dev/null; cat <<'END'\n\(reply)\nEND")
    var item = CatalogueItem(id: "x", kind: kind, title: "From the search")
    item.browseID = "MPREb"
    return try await Catalogue(bridge: fake.bridge()).page(of: item)
  }

  @Test func anAlbumIsOneListOfSongs() async throws {
    let page = try #require(
      try await page(
        #"{"ok":true,"title":"Hits","artist":"One","year":"1999","art":"https://x.test/a.jpg","items":[{"id":"a","videoId":"a","title":"A"},{"title":"no id"}]}"#,
        .album))
    #expect(page.title == "Hits" && page.artist == "One" && page.year == "1999")
    #expect(page.sections.map(\.items.count) == [1])
  }

  @Test func anArtistHasShelvesAndEmptyOnesAreLeftOut() async throws {
    let page = try #require(
      try await page(
        #"{"ok":true,"title":"One","sections":[{"title":"Songs","items":[{"id":"a"}]},{"title":"Albums","items":[]}]}"#,
        .artist))
    #expect(page.sections.map(\.title) == ["Songs"])
  }

  @Test func aSongHasNoPage() async throws { #expect(try await page("{}", .song) == nil) }

  @Test func aDownloadWithoutAFileIsTooLong() async throws {
    let fake = try FakePayload(python: #"echo '{"ok":true,"url":"https://x.test"}'"#)
    await #expect(throws: HelperError.tooLarge) {
      try await Catalogue(bridge: fake.bridge()).download("a", into: fake.root)
    }
  }

  @Test func aFileIsReadWithItsTags() async throws {
    let fake = try FakePayload(
      python: #"echo '{"ok":true,"items":[{"id":"local_1","localPath":"/m/a.flac","localStamp":"s","title":"A","seconds":61,"art":"file:///c/a%20b.jpg?v=3"}]}'"#)
    let tracks = try await MusicFolders(bridge: fake.bridge(), profile: fake.profile).read(["/m/a.flac"])
    #expect(tracks.map(\.origin) == [.file(path: "/m/a.flac", stamp: "s")])
    #expect(tracks.first?.artwork == URL(filePath: "/c/a b.jpg") && tracks.first?.length == 61)
  }
}
