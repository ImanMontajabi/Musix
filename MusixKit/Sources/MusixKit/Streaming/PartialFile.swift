import Foundation

/// What can go wrong with a song that is played while it comes down.
public enum StreamError: Error, Equatable {
  /// The server would not send it, with fresh addresses too.
  case refused
  /// Nothing came for too long.
  case lost
  /// It is another recording than the one it began with.
  case changed
  /// The disk has no room for it.
  case noSpace
  /// Nobody waits for it any more.
  case cancelled
  /// The server offers nothing that can be played before it is whole.
  case notStreamable
}

/// The bytes of a song, whole or not yet.
protocol ByteSource: AnyObject, Sendable {
  /// Waits until it is known.
  func size(for reading: Reading) throws -> Int
  /// Waits for bytes that are not there yet. Fewer than asked for only at the end.
  func bytes(at offset: Int, count: Int, for reading: Reading) throws -> Data
  /// Has everybody who waits look again.
  func wake()
}

/// One reader of a song's bytes. Its thread waits in there, and `cancel` is how it gets out.
final class Reading: @unchecked Sendable {
  let source: any ByteSource
  private let lock = NSLock()
  private var cancelled = false

  init(_ source: any ByteSource) { self.source = source }

  var isCancelled: Bool { lock.withLock { cancelled } }

  func cancel() {
    lock.withLock { cancelled = true }
    source.wake()
  }

  func size() throws -> Int { try source.size(for: self) }
  func bytes(at offset: Int, count: Int) throws -> Data { try source.bytes(at: offset, count: count, for: self) }
}

/// A file that is all there.
final class WholeFile: ByteSource {
  private let handle: FileHandle
  private let length: Int

  init(_ url: URL) throws {
    handle = try FileHandle(forReadingFrom: url)
    length = Int(try handle.seekToEnd())
  }

  func size(for reading: Reading) -> Int { length }
  func bytes(at offset: Int, count: Int, for reading: Reading) throws -> Data {
    try handle.read(at: offset, count: min(count, length - offset))
  }
  func wake() {}
}

extension FileHandle {
  /// Without moving the handle's own place, so that several can read at once.
  fileprivate func read(at offset: Int, count: Int) throws -> Data {
    guard count > 0, offset >= 0 else { return Data() }
    var data = Data(count: count), done = 0
    while done < count {
      let got = data.withUnsafeMutableBytes { pread(fileDescriptor, $0.baseAddress! + done, count - done, off_t(offset + done)) }
      if got < 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
      if got == 0 { break }
      done += got
    }
    data.count = done
    return data
  }
}

/// A file that fills up while it is read, in whatever order the reader needs it.
final class PartialFile: ByteSource, @unchecked Sendable {
  let url: URL
  private let handle: FileHandle
  private let state = NSCondition()
  private var length: Int?
  private var have = IndexSet()
  /// Where the reader is: what it needs next is somewhere from here on.
  private var place = 0
  private var failure: (any Error)?
  private var missed: (@Sendable () -> Void)?

  init(_ url: URL) throws {
    self.url = url
    try Data().write(to: url)
    handle = try FileHandle(forUpdating: url)
  }

  // MARK: Reading

  func size(for reading: Reading) throws -> Int {
    state.lock()
    defer { state.unlock() }
    while true {
      if reading.isCancelled { throw StreamError.cancelled }
      if let length { return length }
      if let failure { throw failure }
      state.wait()
    }
  }

  func bytes(at offset: Int, count: Int, for reading: Reading) throws -> Data {
    state.lock()
    defer { state.unlock() }
    while true {
      if reading.isCancelled { throw StreamError.cancelled }
      if let length {
        let end = min(offset + count, length)
        guard offset >= 0, offset < end else { return Data() }
        place = offset
        if have.contains(integersIn: offset..<end) { return try handle.read(at: offset, count: end - offset) }
      }
      // After looking: what is there can be played, whatever became of the rest.
      if let failure { throw failure }
      missed?()
      state.wait()
    }
  }

  func wake() {
    state.lock()
    state.broadcast()
    state.unlock()
  }

  // MARK: Filling

  var size: Int? { state.withLock { length } }
  var count: Int { state.withLock { have.count } }
  var isWhole: Bool { state.withLock { length.map { have.count == $0 } ?? false } }

  /// What to fetch next: the first gap from where the reader is, and once there is none, the first of all.
  var gap: Range<Int>? {
    state.withLock {
      guard let length else { return 0..<Int.max }
      let missing = IndexSet(integersIn: 0..<length).subtracting(have)
      return missing.rangeView(of: min(place, length)..<length).first ?? missing.rangeView.first
    }
  }

  /// Called when the reader has to wait, which may be somewhere else than what is on its way.
  func whenMissed(_ body: (@Sendable () -> Void)?) { state.withLock { missed = body } }

  func begin(size: Int) {
    state.withLock {
      length = size
      state.broadcast()
    }
  }

  func write(_ data: Data, at offset: Int) throws {
    guard !data.isEmpty else { return }
    try data.withUnsafeBytes { bytes in
      var done = 0
      while done < bytes.count {
        let wrote = pwrite(handle.fileDescriptor, bytes.baseAddress! + done, bytes.count - done, off_t(offset + done))
        guard wrote > 0 else { throw errno == ENOSPC ? StreamError.noSpace : POSIXError(.init(rawValue: errno) ?? .EIO) }
        done += wrote
      }
    }
    state.withLock {
      have.insert(integersIn: offset..<offset + data.count)
      state.broadcast()
    }
  }

  /// What has come so far can still be read.
  func fail(_ error: any Error) {
    state.withLock {
      failure = error
      state.broadcast()
    }
  }

  var error: (any Error)? { state.withLock { failure } }
}
