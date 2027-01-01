import AVFAudio

/// One song, read in order as buffers in the signal chain's own format.
///
/// The chain never changes format for a song. That is what lets two songs of different sample rates follow each other
/// on one player without a gap, and overlap on two without rewiring anything.
final class SongReader {
  private let file: AVAudioFile
  private let format: AVAudioFormat
  private let gain: Float
  /// Nil when the file is in the chain's format already, whose samples are then passed on exactly as they are.
  private let converter: AVAudioConverter?
  private let tempo: Tempo
  /// Nil for a song as it was recorded.
  private var stage: TempoStage?
  private var isAtEnd = false

  init(_ url: URL, format: AVAudioFormat, gain: Float, tempo: Tempo = .asRecorded) throws {
    file = try AVAudioFile(forReading: url)
    self.format = format
    self.gain = gain
    self.tempo = tempo
    stage = tempo == .asRecorded ? nil : try TempoStage(tempo, format: format)
    if file.processingFormat == format {
      converter = nil
    } else {
      guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else {
        throw AudioEngine.Problem.unsupported
      }
      converter.sampleRateConverterQuality = .max
      converter.downmix = file.processingFormat.channelCount > format.channelCount
      self.converter = converter
    }
  }

  /// In seconds of the song, whatever the tempo.
  var length: Double { Double(file.length) / file.processingFormat.sampleRate }

  func seek(to seconds: Double) throws {
    let frame = AVAudioFramePosition((seconds * file.processingFormat.sampleRate).rounded())
    file.framePosition = min(max(0, frame), file.length)
    converter?.reset()
    if stage != nil { stage = try TempoStage(tempo, format: format) }
    isAtEnd = false
  }

  /// The next stretch of the song, or nil at its end.
  func read(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
    guard !isAtEnd else { return nil }
    let buffer = try stage.map { try $0.read(frames, from: decode) } ?? decode(frames)
    guard let buffer, buffer.frameLength > 0 else {
      isAtEnd = true
      return nil
    }
    if gain != 1, let channels = buffer.floatChannelData {
      for channel in 0..<Int(format.channelCount) {
        for frame in 0..<Int(buffer.frameLength) { channels[channel][frame] *= gain }
      }
    }
    return buffer
  }

  private func decode(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
    let buffer = try converter.map { try convert(frames, with: $0) } ?? readDirectly(frames, from: file)
    return buffer.flatMap { $0.frameLength > 0 ? $0 : nil }
  }

  private func readDirectly(_ frames: AVAudioFrameCount, from file: AVAudioFile) throws -> AVAudioPCMBuffer? {
    guard file.framePosition < file.length,
      let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)
    else { return nil }
    try file.read(into: buffer)
    return buffer
  }

  private func convert(_ frames: AVAudioFrameCount, with converter: AVAudioConverter) throws -> AVAudioPCMBuffer? {
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
    // Called back on this thread, before `convert` returns.
    nonisolated(unsafe) var failure: (any Error)?
    nonisolated(unsafe) let source = self
    var problem: NSError?
    let status = converter.convert(to: output, error: &problem) { wanted, status in
      do {
        if let input = try source.readDirectly(max(wanted, 4096), from: source.file), input.frameLength > 0 {
          status.pointee = .haveData
          return input
        }
      } catch { failure = error }
      status.pointee = .endOfStream
      return nil
    }
    if let failure { throw failure }
    if status == .error { throw problem ?? AudioEngine.Problem.unsupported }
    return output
  }
}
