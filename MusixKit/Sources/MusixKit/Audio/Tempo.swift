import AVFAudio

/// How fast a song plays, and how high.
public struct Tempo: Sendable, Equatable {
  /// 1 is as recorded.
  public var speed: Double
  /// In cents: 100 is a semitone up.
  public var pitch: Double

  public init(speed: Double = 1, pitch: Double = 0) {
    self.speed = min(max(0.25, speed), 4)
    self.pitch = min(max(-2400, pitch), 2400)
  }

  /// Faster is higher and slower is lower, as with a record.
  public static func record(speed: Double) -> Tempo { Tempo(speed: speed, pitch: 1200 * log2(speed)) }
  public static let asRecorded = Tempo()
}

/// Changes the tempo of a song while it is decoded, ahead of being played.
///
/// Apple's unit for it does not belong in the chain that is heard: even bypassed it reads thousands of frames ahead of
/// what it gives out, so a pause would play on, a seek would start with silence, and the player's time would not be
/// the song's. Here it can read ahead as it likes.
final class TempoStage {
  /// What the unit reads from. A player node instead is given its buffers by way of another thread, and on a busy Mac
  /// the rendering can be there first and find silence.
  ///
  /// Unchecked, because the one thread that calls `read` also runs the block: that is what rendering offline does.
  private final class Feed: @unchecked Sendable {
    private var buffers: [AVAudioPCMBuffer] = []
    /// Frames already taken from the first of them.
    private var taken = 0

    func add(_ buffer: AVAudioPCMBuffer) { buffers.append(buffer) }

    /// False when there was nothing left, and all of it is silence.
    func fill(_ output: UnsafeMutablePointer<AudioBufferList>, frames: Int) -> Bool {
      let channels = UnsafeMutableAudioBufferListPointer(output)
      var done = 0
      while done < frames, let buffer = buffers.first {
        let count = min(frames - done, Int(buffer.frameLength) - taken)
        for (index, channel) in channels.enumerated() {
          guard let to = channel.mData?.assumingMemoryBound(to: Float.self), let from = buffer.floatChannelData else {
            continue
          }
          (to + done).update(from: from[index] + taken, count: count)
        }
        done += count
        taken += count
        if taken == Int(buffer.frameLength) {
          buffers.removeFirst()
          taken = 0
        }
      }
      for channel in channels {
        guard let to = channel.mData?.assumingMemoryBound(to: Float.self) else { continue }
        (to + done).update(repeating: 0, count: frames - done)
      }
      return done > 0
    }
  }

  private let engine = AVAudioEngine()
  private let feed = Feed()
  private let unit = AVAudioUnitTimePitch()
  private let format: AVAudioFormat
  private let speed: Double
  /// Frames given in, and frames given out.
  private var taken: AVAudioFramePosition = 0
  private var given: AVAudioFramePosition = 0
  private var isSourceAtEnd = false
  private var latency: AVAudioFrameCount
  private static let most: AVAudioFrameCount = 4096

  init(_ tempo: Tempo, format: AVAudioFormat) throws {
    self.format = format
    speed = tempo.speed
    unit.rate = Float(tempo.speed)
    unit.pitch = Float(tempo.pitch)
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: Self.most)
    let feed = feed
    let source = AVAudioSourceNode(format: format) { isSilence, _, frames, output in
      isSilence.pointee = ObjCBool(!feed.fill(output, frames: Int(frames)))
      return noErr
    }
    engine.attach(source)
    engine.attach(unit)
    try engine.connectNode(source, to: unit, format: format)
    try engine.connectNode(unit, to: engine.mainMixerNode, format: format)
    latency = AVAudioFrameCount((unit.latency * format.sampleRate).rounded())
    try engine.start()
  }

  deinit {
    engine.stop()
  }

  /// Nil at the end of what `source` has.
  func read(
    _ frames: AVAudioFrameCount, from source: (AVAudioFrameCount) throws -> AVAudioPCMBuffer?
  ) throws -> AVAudioPCMBuffer? {
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
    while output.frameLength < frames {
      // Enough for what is asked and for what the unit reads ahead.
      let wanted = Double(given) * speed + Double(frames + latency) * speed + 32_768
      while !isSourceAtEnd, Double(taken) < wanted {
        guard let input = try source(16_384) else {
          isSourceAtEnd = true
          break
        }
        feed.add(input)
        taken += AVAudioFramePosition(input.frameLength)
      }
      var count = min(Self.most, latency > 0 ? latency : frames - output.frameLength)
      if isSourceAtEnd, latency == 0 {
        let left = AVAudioFramePosition((Double(taken) / speed).rounded()) - given
        guard left > 0 else { break }
        count = min(count, AVAudioFrameCount(clamping: left))
      }
      guard let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
        try engine.renderOffline(count, to: part) == .success
      else { throw AudioEngine.Problem.unsupported }
      if latency > 0 {
        latency -= min(latency, part.frameLength)
        continue
      }
      for channel in 0..<Int(format.channelCount) {
        (output.floatChannelData![channel] + Int(output.frameLength))
          .update(from: part.floatChannelData![channel], count: Int(part.frameLength))
      }
      output.frameLength += part.frameLength
      given += AVAudioFramePosition(part.frameLength)
    }
    return output.frameLength > 0 ? output : nil
  }
}
