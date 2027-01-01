import Foundation
import Network
import Synchronization

@testable import MusixKit

/// A web server on this Mac that answers as it is told to, for the sources that talk to one.
final class ApiServer: Sendable {
  struct Request: Sendable {
    var method: String
    var path: String
    /// From the address and, for a form, from the body.
    var query: [String: [String]]
    var headers: [String: String]
    var body: Data

    subscript(name: String) -> String? { query[name]?.first }
    var json: JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: body)) ?? .null }
  }
  struct Answer: Sendable {
    var status = 200
    var type = "application/json"
    var headers: [String: String] = [:]
    var body = Data()
    /// Leaves whoever asked waiting.
    var isNever = false

    static func json(_ text: String) -> Answer { Answer(body: Data(text.utf8)) }
    static func status(_ status: Int) -> Answer { Answer(status: status) }
  }

  private let asked = Mutex<[Request]>([])
  private let asleep = Mutex<[NWConnection]>([])
  private let answer: Mutex<@Sendable (Request) -> Answer>
  private let listener: NWListener
  private let queue = DispatchQueue(label: "api server")

  init(_ answer: @escaping @Sendable (Request) -> Answer) async throws {
    self.answer = Mutex(answer)
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self, queue] connection in
      connection.start(queue: queue)
      self?.receive(connection, Data())
    }
    listener.start(queue: queue)
    while listener.port == nil || listener.port == .any { try await Task.sleep(for: .milliseconds(2)) }
  }

  deinit {
    listener.cancel()
    asleep.withLock { $0.forEach { $0.cancel() } }
  }

  var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
  var requests: [Request] { asked.withLock { $0 } }
  func change(_ other: @escaping @Sendable (Request) -> Answer) { answer.withLock { $0 = other } }

  private func receive(_ connection: NWConnection, _ so: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, _, error in
      guard let self, let data, error == nil else { return connection.cancel() }
      let all = so + data
      guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return receive(connection, all) }
      let lines = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
      var headers: [String: String] = [:]
      for line in lines.dropFirst() {
        let parts = line.split(separator: ":", maxSplits: 1)
        headers[parts[0].lowercased()] = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
      }
      let body = all[end.upperBound...]
      guard body.count >= headers["content-length"].flatMap({ Int($0) }) ?? 0 else { return receive(connection, all) }
      reply(connection, lines[0], headers, Data(body))
    }
  }

  private func reply(_ connection: NWConnection, _ line: String, _ headers: [String: String], _ body: Data) {
    let words = line.split(separator: " "), address = words[1].split(separator: "?", maxSplits: 1)
    var text = address.count > 1 ? String(address[1]) : ""
    if headers["content-type"] == "application/x-www-form-urlencoded" { text = String(decoding: body, as: UTF8.self) }
    var query: [String: [String]] = [:]
    for pair in text.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1).map { $0.removingPercentEncoding ?? "" }
      query[parts[0], default: []].append(parts.count > 1 ? parts[1] : "")
    }
    let request = Request(
      method: String(words[0]), path: String(address[0]).removingPercentEncoding ?? "", query: query, headers: headers,
      body: body)
    asked.withLock { $0.append(request) }
    var answer = answer.withLock { $0 }(request)
    if answer.isNever { return asleep.withLock { $0.append(connection) } }
    if answer.type.hasPrefix("audio/"), let range = headers["range"] {
      let ends = range.split(separator: "=")[1].split(separator: "-").compactMap { Int($0) }, size = answer.body.count
      let part = ends[0]..<min(size, ends[1] + 1)
      answer.status = 206
      answer.headers["Content-Range"] = "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(size)"
      answer.body = answer.body[part]
    }
    var head = "HTTP/1.1 \(answer.status) X\r\nContent-Length: \(answer.body.count)\r\nContent-Type: \(answer.type)\r\n"
    for (name, value) in answer.headers { head += "\(name): \(value)\r\n" }
    connection.send(
      content: Data((head + "Connection: close\r\n\r\n").utf8) + answer.body, isComplete: true,
      completion: .contentProcessed { _ in connection.cancel() })
  }
}
