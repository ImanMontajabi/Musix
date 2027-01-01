import Foundation
import Synchronization
import os

/// Where a song can be had from.
public struct StreamAddress: Sendable, Equatable {
  public var url: URL
  public var headers: [String: String]

  public init(url: URL, headers: [String: String] = [:]) {
    self.url = url
    self.headers = headers
  }
}

/// Brings a song down in pieces: wherever the player reads first, and the rest after that.
///
/// It knows nothing about who sends the song. All a source has to have is an address that answers to `Range`, and a way
/// to get a fresh one when it does not answer any more: YouTube's are refused at random and run out after some hours.
struct SongDownload: Sendable {
  /// Gives an address. The number is how many in a row have been refused before it, for a source that can ask in
  /// different ways.
  typealias Address = @Sendable (_ refusals: Int) async throws -> StreamAddress

  let file: PartialFile
  let session: URLSession
  let address: Address
  /// What to wait, in seconds, before trying again after nothing came.
  var pauses = Self.pauses

  static let pauses = [0.5, 1, 2, 4, 8, 15]
  /// How many addresses in a row may be refused.
  private static let mostRefusals = 3
  /// Bytes that must be left on the disk.
  private static let spared = 500 << 20
  /// YouTube slows down a request for much more than this.
  private static let most = 8 << 20
  /// When the reader needs something this far ahead of what is coming, it is quicker to ask for it.
  private static let reach = 256 << 10
  private static let log = Logger(subsystem: "Musix", category: "stream")

  private enum Trouble: Error { case refused, nothingCame }

  /// Until the song is whole. Whatever goes wrong is in the file afterwards, for the one who reads it.
  func run() async {
    do { try await fill() } catch is CancellationError { file.fail(StreamError.cancelled) } catch {
      Self.log.error("a song broke off: \(String(describing: error), privacy: .public)")
      file.fail(error)
    }
  }

  private func fill() async throws {
    var refusals = 0, failures = 0, hasWorked = false
    var current = try await address(0)
    while let gap = file.gap {
      try Task.checkCancellation()
      let before = file.count
      do {
        try await fetch(gap.lowerBound..<min(gap.upperBound, gap.lowerBound + Self.most), from: current)
        hasWorked = true
        failures = 0
      } catch Trouble.refused {
        // One that has worked has run out: ask the same way again. Otherwise it may be the way.
        refusals = hasWorked ? 0 : refusals + 1
        hasWorked = false
        Self.log.info("an address was refused, asking for another")
        current = try await renewed(&refusals)
      } catch Trouble.nothingCame {
        if file.count > before {
          failures = 0
          hasWorked = true
        }
        guard failures < pauses.count else { throw StreamError.lost }
        try await Task.sleep(for: .seconds(pauses[failures]))
        failures += 1
      }
    }
  }

  /// What is wrong with another way of asking says nothing about the song, so that counts as one more refusal.
  private func renewed(_ refusals: inout Int) async throws -> StreamAddress {
    while refusals < Self.mostRefusals {
      do { return try await address(refusals) } catch {
        try Task.checkCancellation()
        refusals += 1
      }
    }
    throw StreamError.refused
  }

  private func fetch(_ range: Range<Int>, from address: StreamAddress) async throws {
    var request = URLRequest(url: address.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    for (name, value) in address.headers { request.setValue(value, forHTTPHeaderField: name) }
    // Compressed, the bytes would not be where they are counted.
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
    // The data as it arrives. Held back to be written in larger pieces, it could be what the reader waits for.
    let answer = Answer(), task = session.dataTask(with: request)
    task.delegate = answer
    task.resume()
    // A request that hangs brings nothing by which to notice that something else is needed now.
    file.whenMissed { answer.look() }
    defer {
      file.whenMissed(nil)
      task.cancel()
    }
    do {
      var at: Int?, end = range.upperBound
      for try await part in answer.parts {
        switch part {
        case .head(let response): (at, end) = try begin(response, asked: range)
        case .data(let data):
          guard let place = at else { continue }
          try file.write(data, at: place)
          at = place + data.count
        case .look: break
        }
        // The reader has gone elsewhere, or what follows is there already.
        guard let next = file.gap else { return }
        if answer.isPartial, let at, !(at...at + Self.reach).contains(next.lowerBound) { return }
      }
      try Task.checkCancellation()
      if (at ?? 0) < end { throw Trouble.nothingCame }
    } catch let error as URLError where error.code != .cancelled {
      throw Trouble.nothingCame
    } catch is URLError {
      throw CancellationError()
    }
  }

  /// Where in the song the answer begins and ends.
  private func begin(_ response: URLResponse, asked range: Range<Int>) throws -> (Int, Int) {
    guard let response = response as? HTTPURLResponse else { throw StreamError.notStreamable }
    let size: Int?, at: Int
    switch response.statusCode {
    case 206:
      // bytes 0-99/1234
      size = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) }
      at = range.lowerBound
    case 200:
      // A server that does not know `Range` sends all of it, from the start.
      size = response.expectedContentLength > 0 ? Int(response.expectedContentLength) : nil
      at = 0
    case 401, 403, 404, 410: throw Trouble.refused
    case 408, 429, 500...: throw Trouble.nothingCame
    default: throw StreamError.refused
    }
    guard let size, size > 0 else { throw StreamError.notStreamable }
    if let known = file.size {
      guard known == size else { throw StreamError.changed }
    } else {
      let folder = file.url.deletingLastPathComponent()
      let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage
      if let free, free < Int64(size + Self.spared) { throw StreamError.noSpace }
      file.begin(size: size)
    }
    return (at, response.statusCode == 206 ? min(range.upperBound, size) : size)
  }

  /// What a request is answered with, as it comes.
  private final class Answer: NSObject, URLSessionDataDelegate, Sendable {
    enum Part: Sendable {
      case head(URLResponse)
      case data(Data)
      /// Nothing has come, but the reader waits for something.
      case look
    }

    let parts: AsyncThrowingStream<Part, any Error>
    private let coming: AsyncThrowingStream<Part, any Error>.Continuation
    private let partial = Mutex(false)

    override init() { (parts, coming) = AsyncThrowingStream.makeStream() }

    /// The server sent the range it was asked for, so that asking for another is worth it.
    var isPartial: Bool { partial.withLock { $0 } }

    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
      partial.withLock { $0 = (response as? HTTPURLResponse)?.statusCode == 206 }
      coming.yield(.head(response))
      return .allow
    }
    func look() { coming.yield(.look) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { coming.yield(.data(data)) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
      coming.finish(throwing: error)
    }
  }
}
