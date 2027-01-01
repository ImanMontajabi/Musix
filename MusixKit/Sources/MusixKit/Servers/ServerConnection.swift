import Foundation

/// The requests to music servers, and what can go wrong with them.
///
/// Nothing is sent on to another address: the secrets in a request are for the server they were given to. Nothing is
/// cached either, because the cache would hold them too.
struct ServerConnection: Sendable {
  static let most = 16 << 20
  let session: URLSession

  init(network: NetworkSettings) {
    let configuration = network.sessionConfiguration()
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForRequest = 20
    session = URLSession(configuration: configuration, delegate: StayingHere(), delegateQueue: nil)
  }

  func data(for request: URLRequest, atMost most: Int = Self.most) async throws -> (Data, HTTPURLResponse) {
    let data: Data, response: URLResponse
    do { (data, response) = try await session.data(for: request) } catch { throw Self.reason(of: error) }
    guard let response = response as? HTTPURLResponse else { throw ServerError.unreachable }
    switch response.statusCode {
    case 200..<300: break
    case 300..<400: throw ServerError.movedElsewhere
    case 401: throw ServerError.signedOut
    case 403: throw ServerError.notAllowed
    case 404, 410: throw ServerError.gone
    default: throw ServerError.unreachable
    }
    guard data.count <= most else { throw ServerError.tooLarge }
    return (data, response)
  }

  /// Brings a whole song into `folder`, for what cannot be played while it comes.
  func file(at address: StreamAddress, into folder: URL) async throws -> URL {
    var request = URLRequest(url: address.url, timeoutInterval: 60)
    for (name, value) in address.headers { request.setValue(value, forHTTPHeaderField: name) }
    let temporary: URL, response: URLResponse
    do { (temporary, response) = try await session.download(for: request) } catch { throw Self.reason(of: error) }
    let file = folder.appending(path: "song")
    try FileManager.default.moveItem(at: temporary, to: file)
    let type = response.mimeType ?? ""
    // A server that cannot says so in words, with the status of a success.
    guard (response as? HTTPURLResponse)?.statusCode == 200, !["json", "xml", "html"].contains(where: type.contains)
    else { throw StreamError.refused }
    return file
  }

  static func reason(of error: any Error) -> any Error {
    guard let error = error as? URLError else { return error }
    return switch error.code {
    case .cancelled: CancellationError()
    case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: ServerError.certificate
    case .notConnectedToInternet, .dataNotAllowed: ServerError.noNetwork
    default: ServerError.unreachable
    }
  }

  private final class StayingHere: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async -> URLRequest? { nil }
  }
}

extension JSONValue {
  /// A text, or a number where a server writes its ids as numbers.
  var text: String? {
    switch self {
    case .string(let string): string.isEmpty ? nil : string
    case .number(let number): Int(exactly: number).map(String.init)
    default: nil
    }
  }
}

extension URLComponents {
  /// Everything but letters, numbers and `-._~` is escaped: a plus in a name stays a plus.
  static func form(_ parameters: [(String, String)]) -> String {
    func escape(_ text: String) -> String {
      text.addingPercentEncoding(
        withAllowedCharacters: CharacterSet(
          charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }
    return parameters.map { "\(escape($0))=\(escape($1))" }.joined(separator: "&")
  }
}
