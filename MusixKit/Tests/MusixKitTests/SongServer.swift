import Foundation
import Network
import Synchronization

@testable import MusixKit

/// A web server on this Mac that sends one song, and can be slow, refuse, hang up or hold back.
final class SongServer: Sendable {
  struct Behaviour {
    var bytesPerSecond: Int?
    /// Nothing from here on is sent until this is raised.
    var heldFrom = Int.max
    /// The status given to requests whose address has this path.
    var refused: [String: Int] = [:]
    /// Hangs up after this many bytes, this many times.
    var hangUpAfter = 0
    var hangUps = 0
    /// Hangs up whenever it gets to this byte.
    var brokenAt = Int.max
    var knowsRanges = true
    var tellsSize = true
  }
  struct Request: Sendable, Equatable {
    var path: String
    var from: Int
  }

  let behaviour: Mutex<Behaviour>
  private let data: Mutex<Data>
  private let asked = Mutex<[Request]>([])
  private let sent = Mutex(0)
  private let listener: NWListener
  private let queue = DispatchQueue(label: "song server")

  init(_ data: Data, _ change: (inout Behaviour) -> Void = { _ in }) async throws {
    var behaviour = Behaviour()
    change(&behaviour)
    self.behaviour = Mutex(behaviour)
    self.data = Mutex(data)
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

  deinit { listener.cancel() }

  var requests: [Request] { asked.withLock { $0 } }
  /// How much has been sent, over all requests.
  var bytes: Int { sent.withLock { $0 } }
  func change(_ body: (inout Behaviour) -> Void) { behaviour.withLock { body(&$0) } }
  func replace(with other: Data) { data.withLock { $0 = other } }
  func address(_ path: String = "song") -> StreamAddress {
    StreamAddress(url: URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/\(path)")!)
  }

  private func receive(_ connection: NWConnection, _ so: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, error in
      guard let self, let data, error == nil else { return connection.cancel() }
      let all = so + data
      guard all.suffix(4).elementsEqual("\r\n\r\n".utf8) else { return receive(connection, all) }
      answer(connection, String(decoding: all, as: UTF8.self))
    }
  }

  private func answer(_ connection: NWConnection, _ text: String) {
    let lines = text.split(separator: "\r\n"), path = String(lines[0].split(separator: " ")[1].dropFirst())
    let now = behaviour.withLock { $0 }, size = data.withLock { $0.count }
    var range = 0..<size
    if let line = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }), now.knowsRanges {
      let ends = line.split(separator: "=")[1].split(separator: "-").compactMap { Int($0) }
      range = ends[0]..<min(size, ends[1] + 1)
    }
    asked.withLock { $0.append(Request(path: path, from: range.lowerBound)) }
    if let status = now.refused[path] {
      let head = "HTTP/1.1 \(status) No\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      return connection.send(content: Data(head.utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
    var head = now.knowsRanges ? "HTTP/1.1 206 Some\r\n" : "HTTP/1.1 200 All\r\n"
    if now.knowsRanges { head += "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(size)\r\n" }
    if now.tellsSize { head += "Content-Length: \(range.count)\r\n" }
    // Without a type macOS waits for enough data to guess one.
    connection.send(content: Data((head + "Content-Type: audio/mp4\r\nConnection: close\r\n\r\n").utf8), completion: .contentProcessed { _ in })
    send(connection, range, done: 0)
  }

  private func send(_ connection: NWConnection, _ range: Range<Int>, done: Int) {
    guard connection.state == .ready else { return }
    let now = behaviour.withLock { $0 }, at = range.lowerBound + done
    guard at < range.upperBound else {
      return connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
    if now.hangUps > 0, done >= now.hangUpAfter {
      behaviour.withLock { $0.hangUps -= 1 }
      return connection.cancel()
    }
    guard at < now.brokenAt else { return connection.cancel() }
    guard at < now.heldFrom else {
      return queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in self?.send(connection, range, done: done) }
    }
    let piece = now.bytesPerSecond.map { max(1, $0 / 100) } ?? 65_536
    let end = min(range.upperBound, at + piece, now.heldFrom, now.brokenAt)
    let part = data.withLock { $0[at..<end] }
    connection.send(content: part, completion: .contentProcessed { [weak self, queue] error in
      guard error == nil else { return connection.cancel() }
      guard let self else { return }
      sent.withLock { $0 += part.count }
      let wait = now.bytesPerSecond == nil ? 0 : 10
      queue.asyncAfter(deadline: .now() + .milliseconds(wait)) { [weak self] in self?.send(connection, range, done: done + part.count) }
    })
  }
}

extension Fixture {
  static func data(_ name: String) -> Data { try! Data(contentsOf: url(name)) }

  /// The sound of `fragments.m4a` over and over, 12 seconds each, laid out like a recording of that length.
  static func long(times: Int) -> Data {
    let one = data("fragments.m4a")
    func number(_ at: Int) -> Int { one[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
    func big(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
    var at = 0, head = Data(), index = 0..<0, sound = Data()
    while at < one.count {
      let end = at + number(at)
      switch String(decoding: one[at + 4..<at + 8], as: UTF8.self) {
      case "ftyp", "moov": head += one[at..<end]
      case "sidx": index = at..<end
      case "moof", "mdat": sound += one[at..<end]
      default: break
      }
      at = end
    }
    // Up to its number of entries, which is the last two bytes before them.
    let isLong = one[index.lowerBound + 8] != 0, start = index.lowerBound + (isLong ? 40 : 32)
    // The last packet counts in full, or it would be one piece after another with something missing between.
    let entries = one[start..<index.upperBound - 8] + big(530_432 - 5 * 89_088) + one[index.upperBound - 4..<index.upperBound]
    let count = entries.count / 12 * times
    var result = head
    result += big(start - index.lowerBound + entries.count * times)
    result += one[index.lowerBound + 4..<start - 2]
    result += withUnsafeBytes(of: UInt16(count).bigEndian) { Data($0) }
    for _ in 0..<times { result += entries }
    for _ in 0..<times { result += sound }
    return result
  }
}
