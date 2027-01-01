import Foundation
import Network

/// How everything Musix starts reaches the internet: each helper process, and the app's own requests.
///
/// One value, handed out in one place, so that a proxy cannot be honoured by one of them and forgotten by another.
public struct NetworkSettings: Sendable, Equatable {
  public struct Proxy: Sendable, Equatable {
    public enum Kind: String, Sendable { case http, socks5 }
    public var kind: Kind
    public var host: String
    public var port: UInt16
    public var username: String?
    public var password: String?

    public init(kind: Kind, host: String, port: UInt16, username: String? = nil, password: String? = nil) {
      self.kind = kind
      self.host = host
      self.port = port
      self.username = username
      self.password = password
    }
  }

  /// Nil means what the Mac itself is set to.
  public var proxy: Proxy?

  public init(proxy: Proxy? = nil) { self.proxy = proxy }

  public static let system = NetworkSettings()

  /// What a helper process is given. Never put this in its arguments: every process on the Mac can read those.
  ///
  /// Empty without a proxy of our own, and that matters: Python asks macOS for its proxy only while none of these
  /// variables exists, `NO_PROXY` included.
  var environment: [String: String] {
    guard let proxy else { return [:] }
    // The helpers' own loopback servers are never behind the proxy.
    return [
      "HTTP_PROXY": proxy.url, "HTTPS_PROXY": proxy.url, "ALL_PROXY": proxy.url, "NO_PROXY": "127.0.0.1,localhost,::1",
    ]
  }

  /// The configuration every `URLSession` in the app is made from.
  public func sessionConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.default
    if let proxy, let port = NWEndpoint.Port(rawValue: proxy.port) {
      let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(proxy.host), port: port)
      var settings =
        switch proxy.kind {
        case .http: ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5: ProxyConfiguration(socksv5Proxy: endpoint)
        }
      if let username = proxy.username { settings.applyCredential(username: username, password: proxy.password ?? "") }
      settings.excludedDomains = ["127.0.0.1", "localhost", "::1"]
      configuration.proxyConfigurations = [settings]
    }
    return configuration
  }
}

extension NetworkSettings.Proxy: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  /// `socks5h` has the proxy look the host names up too, so they do not leak to the local resolver.
  fileprivate var url: String {
    var components = URLComponents()
    components.scheme = kind == .http ? "http" : "socks5h"
    components.host = host.contains(":") ? "[\(host)]" : host
    components.port = Int(port)
    components.user = username
    components.password = password
    return components.string ?? ""
  }

  /// Without the password, because descriptions end up in logs and error messages.
  public var description: String { "\(kind.rawValue)://\(username.map { "\($0)@" } ?? "")\(host):\(port)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["proxy": description]) }
}
