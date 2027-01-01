import AVFAudio

/// Where a deck gets a song's sound from.
protocol SongFeed: AnyObject {
  /// In seconds of the song, whatever the tempo.
  var length: Double { get }
  /// Never waits: what is not there yet is `.waiting`.
  func next(_ frames: AVAudioFrameCount) throws -> Fed
}

enum Fed {
  case sound(AVAudioPCMBuffer)
  case waiting
  case over
  /// It breaks off here.
  case broken(any Error)
}

/// A file is always there, so it is decoded when it is asked for.
extension SongReader: SongFeed {
  func next(_ frames: AVAudioFrameCount) throws -> Fed { try read(frames).map { .sound($0) } ?? .over }
}

/// Decodes a stream on a thread of its own, some way ahead. That thread waits for the network, and nobody else does.
final class SongDecoder: SongFeed {
  let length: Double
  private let work: Work

  init(
    _ stream: SongStream, format: AVAudioFormat, gain: Float, tempo: Tempo, at position: Double,
    chunk: AVAudioFrameCount
  ) {
    length = stream.length
    work = Work(reading: stream.reading(), most: AVAudioFramePosition(format.sampleRate * 2))
    let work = work
    let thread = Thread {
      work.run(chunk) {
        let reader = try SongReader(try stream.samples(work.reading), format: format, gain: gain, tempo: tempo)
        if position > 0 { try reader.seek(to: position) }
        return reader
      }
    }
    thread.name = "Musix decoder"
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  deinit { work.cancel() }

  func next(_ frames: AVAudioFrameCount) -> Fed { work.take() }

  /// What the thread and the engine share.
  private final class Work: @unchecked Sendable {
    let reading: Reading
    private let most: AVAudioFramePosition
    private let state = NSCondition()
    private var ready: [AVAudioPCMBuffer] = []
    private var end: Fed?

    init(reading: Reading, most: AVAudioFramePosition) {
      self.reading = reading
      self.most = most
    }

    func cancel() {
      reading.cancel()
      state.withLock { state.broadcast() }
    }

    func take() -> Fed {
      state.withLock {
        guard !ready.isEmpty else { return end ?? .waiting }
        state.broadcast()
        return .sound(ready.removeFirst())
      }
    }

    func run(_ chunk: AVAudioFrameCount, _ open: () throws -> SongReader) {
      var end = Fed.over
      do {
        let reader = try open()
        while !reading.isCancelled, let buffer = try reader.read(chunk) {
          state.lock()
          ready.append(buffer)
          while !reading.isCancelled, ready.reduce(0, { $0 + AVAudioFramePosition($1.frameLength) }) >= most { state.wait() }
          state.unlock()
        }
      } catch { end = .broken(error) }
      state.withLock { self.end = end }
    }
  }
}
