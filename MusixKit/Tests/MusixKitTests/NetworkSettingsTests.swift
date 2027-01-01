import Foundation
import Testing

@testable import MusixKit

struct NetworkSettingsTests {
  /// With any of these variables set, `NO_PROXY` too, Python stops asking macOS for its proxy.
  @Test func withoutAProxyNothingIsSetSoTheMacsOwnIsUsed() {
    #expect(NetworkSettings.system.environment.isEmpty)
    #expect(NetworkSettings.system.sessionConfiguration().proxyConfigurations.isEmpty)
  }

  @Test func aProxyReachesEveryKindOfRequest() {
    let settings = NetworkSettings(proxy: .init(kind: .http, host: "proxy.example", port: 8080))
    #expect(settings.environment["HTTP_PROXY"] == "http://proxy.example:8080")
    #expect(settings.environment["HTTPS_PROXY"] == "http://proxy.example:8080")
    #expect(settings.environment["NO_PROXY"]?.contains("127.0.0.1") == true)
    #expect(settings.sessionConfiguration().proxyConfigurations.count == 1)
  }

  @Test func credentialsAreEscaped() {
    let proxy = NetworkSettings.Proxy(kind: .socks5, host: "h", port: 1, username: "me@x", password: "p:/@ä")
    #expect(NetworkSettings(proxy: proxy).environment["ALL_PROXY"] == "socks5h://me%40x:p%3A%2F%40%C3%A4@h:1")
  }

  @Test func thePasswordIsNeverInADescription() {
    let settings = NetworkSettings(
      proxy: .init(kind: .http, host: "h", port: 1, username: "me", password: "hunter2"))
    var dumped = ""
    dump(settings, to: &dumped)
    for text in ["\(settings)", String(reflecting: settings), dumped] { #expect(!text.contains("hunter2")) }
  }
}
