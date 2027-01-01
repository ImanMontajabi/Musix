import AVFAudio
import AudioToolbox

/// The sound of a song, decoded but otherwise as it is in the file.
protocol Samples: AnyObject {
  var format: AVAudioFormat { get }
  /// How many there are. Not always exact before the end has been reached.
  var frames: AVAudioFramePosition { get }
  func seek(to frame: AVAudioFramePosition) throws
  /// The next ones, or nil at the end.
  func read(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer?
}

/// Of a file that is all there, in any format macOS reads.
final class FileSamples: Samples {
  private let file: AVAudioFile

  init(_ url: URL) throws { file = try AVAudioFile(forReading: url) }

  var format: AVAudioFormat { file.processingFormat }
  var frames: AVAudioFramePosition { file.length }
  func seek(to frame: AVAudioFramePosition) { file.framePosition = min(max(0, frame), file.length) }

  func read(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
    guard file.framePosition < file.length,
      let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)
    else { return nil }
    try file.read(into: buffer)
    return buffer
  }
}

/// Of an MP4 in fragments.
final class FragmentSamples: Samples {
  private let file: FragmentedMP4
  private let reading: Reading
  private let converter: AVAudioConverter
  /// The packets to come, from one segment.
  private var packets: ArraySlice<Range<Int>> = []
  private var segment = 0
  /// Decoded to get the decoder going, and not part of what was asked for.
  private var dropped = 0
  private var place = 0
  private static let together = 16

  init(_ file: FragmentedMP4, _ reading: Reading) throws {
    self.file = file
    self.reading = reading
    guard let converter = AVAudioConverter(from: file.compressed, to: file.decoded) else {
      throw AudioEngine.Problem.unsupported
    }
    converter.magicCookie = file.compressed.magicCookie
    // The file says itself what comes before the sound.
    converter.primeMethod = .none
    self.converter = converter
    try seek(to: 0)
  }

  var format: AVAudioFormat { file.decoded }
  var frames: AVAudioFramePosition { AVAudioFramePosition(file.frames) }

  func seek(to frame: AVAudioFramePosition) throws {
    place = min(max(0, Int(frame)), file.frames)
    converter.reset()
    let wanted = place + file.delay
    // A packet only sounds right after the ones before it.
    let from = max(0, wanted - 2 * file.framesPerPacket)
    segment = max(0, (file.segments.firstIndex { $0.start > from } ?? file.segments.count) - 1)
    guard segment < file.segments.count else { return }
    let first = (from - file.segments[segment].start) / file.framesPerPacket
    dropped = wanted - file.segments[segment].start - first * file.framesPerPacket
    packets = try file.packets(in: file.segments[segment], reading).ranges.dropFirst(first)
  }

  func read(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
    let wanted = min(Int(frames), file.frames - place)
    guard wanted > 0, let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(wanted)) else {
      return nil
    }
    while Int(result.frameLength) < wanted {
      let count = min(wanted - Int(result.frameLength) + dropped, 16_384)
      guard let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
      // Called back on this thread, before `convert` returns.
      nonisolated(unsafe) var failure: (any Error)?
      nonisolated(unsafe) let source = self
      var problem: NSError?
      let status = converter.convert(to: part, error: &problem) { _, status in
        do {
          if let input = try source.nextPackets() {
            status.pointee = .haveData
            return input
          }
        } catch { failure = error }
        status.pointee = .endOfStream
        return nil
      }
      if let failure { throw failure }
      if status == .error { throw problem ?? AudioEngine.Problem.unsupported }
      let skipped = min(dropped, Int(part.frameLength)), kept = Int(part.frameLength) - skipped
      dropped -= skipped
      for channel in 0..<Int(format.channelCount) where kept > 0 {
        (result.floatChannelData![channel] + Int(result.frameLength))
          .update(from: part.floatChannelData![channel] + skipped, count: kept)
      }
      result.frameLength += AVAudioFrameCount(kept)
      if status == .endOfStream || part.frameLength == 0 { break }
    }
    place += Int(result.frameLength)
    return result.frameLength > 0 ? result : nil
  }

  private func nextPackets() throws -> AVAudioCompressedBuffer? {
    while packets.isEmpty {
      guard segment + 1 < file.segments.count else { return nil }
      segment += 1
      packets = try file.packets(in: file.segments[segment], reading).ranges[...]
    }
    // As many as lie next to each other, so that they are read at once.
    var some = [packets.removeFirst()]
    while some.count < Self.together, let next = packets.first, next.lowerBound == some.last!.upperBound {
      some.append(packets.removeFirst())
    }
    let all = some.first!.lowerBound..<some.last!.upperBound
    let data = try reading.bytes(at: all.lowerBound, count: all.count)
    guard data.count == all.count else { return nil }
    let buffer = AVAudioCompressedBuffer(
      format: file.compressed, packetCapacity: AVAudioPacketCount(some.count),
      maximumPacketSize: max(1, some.map(\.count).max()!))
    data.copyBytes(to: buffer.data.assumingMemoryBound(to: UInt8.self), count: data.count)
    for (index, range) in some.enumerated() {
      buffer.packetDescriptions![index] = AudioStreamPacketDescription(
        mStartOffset: Int64(range.lowerBound - all.lowerBound), mVariableFramesInPacket: 0,
        mDataByteSize: UInt32(range.count))
    }
    buffer.packetCount = AVAudioPacketCount(some.count)
    buffer.byteLength = UInt32(data.count)
    return buffer
  }
}

/// Of any other format macOS reads, from bytes that may still be coming.
final class StreamSamples: Samples {
  /// What the C functions are given to call back with.
  private final class Source {
    let reading: Reading
    /// What went wrong: an `OSStatus` cannot say.
    var failure: (any Error)?
    var audio: AudioFileID?
    var file: ExtAudioFileRef?

    init(_ reading: Reading) { self.reading = reading }

    deinit {
      file.map { _ = ExtAudioFileDispose($0) }
      audio.map { _ = AudioFileClose($0) }
    }
  }

  private let source: Source
  let format: AVAudioFormat
  let frames: AVAudioFramePosition
  /// The format does not say how long it is, and this is a guess.
  let isEstimated: Bool

  init(_ reading: Reading) throws {
    let source = Source(reading)
    self.source = source
    _ = try reading.size()
    func check(_ status: OSStatus) throws {
      if let failure = source.failure { throw failure }
      guard status == noErr else { throw AudioEngine.Problem.unsupported }
    }
    try check(
      AudioFileOpenWithCallbacks(
        Unmanaged.passUnretained(source).toOpaque(),
        { context, offset, count, buffer, got in
          let source = Unmanaged<Source>.fromOpaque(context).takeUnretainedValue()
          do {
            let data = try source.reading.bytes(at: Int(offset), count: Int(count))
            data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
            got.pointee = UInt32(data.count)
            return noErr
          } catch {
            source.failure = error
            got.pointee = 0
            return kAudioFileUnspecifiedError
          }
        }, nil,
        { context in
          Int64((try? Unmanaged<Source>.fromOpaque(context).takeUnretainedValue().reading.size()) ?? 0)
        }, nil, 0, &source.audio))
    guard let audio = source.audio else { throw AudioEngine.Problem.unsupported }
    try check(ExtAudioFileWrapAudioFileID(audio, false, &source.file))
    guard let file = source.file else { throw AudioEngine.Problem.unsupported }

    var description = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &description))
    guard
      let format = AVAudioFormat(
        standardFormatWithSampleRate: description.mSampleRate, channels: min(2, description.mChannelsPerFrame))
    else { throw AudioEngine.Problem.unsupported }
    try check(
      ExtAudioFileSetProperty(
        file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
        format.streamDescription))
    self.format = format
    isEstimated = description.mFormatID == kAudioFormatMPEGLayer3
    if isEstimated {
      // Counting its packets would take the whole file.
      var seconds = 0.0
      size = UInt32(MemoryLayout<Double>.size)
      try check(AudioFileGetProperty(audio, kAudioFilePropertyEstimatedDuration, &size, &seconds))
      frames = AVAudioFramePosition(seconds * description.mSampleRate)
    } else {
      var count: Int64 = 0
      size = UInt32(MemoryLayout<Int64>.size)
      try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &count))
      frames = count
    }
  }

  func seek(to frame: AVAudioFramePosition) throws {
    guard let file = source.file else { return }
    let status = ExtAudioFileSeek(file, max(0, frame))
    if let failure = source.failure { throw failure }
    guard status == noErr else { throw AudioEngine.Problem.unsupported }
  }

  func read(_ frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
    guard let file = source.file, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
    buffer.frameLength = frames
    var count = frames
    let status = ExtAudioFileRead(file, &count, buffer.mutableAudioBufferList)
    if let failure = source.failure { throw failure }
    guard status == noErr else { throw AudioEngine.Problem.unsupported }
    buffer.frameLength = count
    return count > 0 ? buffer : nil
  }
}
