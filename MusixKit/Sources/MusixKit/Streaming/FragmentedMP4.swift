import AVFAudio
import AudioToolbox

/// An MP4 in fragments, which is how YouTube sends its sound.
///
/// Apple's readers want all of such a file before they say how long it is, and then say twice the length. But it has an
/// index at the front, of which second is where in the file. That is all it takes to know the length at once, and to
/// fetch only what a seek needs.
struct FragmentedMP4: @unchecked Sendable {  // AVAudioFormat does not change once it is made.
  struct Segment: Sendable {
    let offset: Int
    let size: Int
    /// In frames of sound, from the start of the track.
    let start: Int
    let frames: Int
  }

  struct Packets: Sendable {
    /// Where each packet is in the file, and how long.
    var ranges: [Range<Int>] = []
  }

  let compressed: AVAudioFormat
  let decoded: AVAudioFormat
  private(set) var segments: [Segment] = []
  /// Frames the encoder put before the sound itself.
  let delay: Int
  private let track: UInt32
  private let defaultSize: Int

  var framesPerPacket: Int { Int(compressed.streamDescription.pointee.mFramesPerPacket) }
  /// Of the sound itself.
  var frames: Int { max(0, (segments.last.map { $0.start + $0.frames } ?? 0) - delay) }

  /// Nil for a file of any other kind, after a look at its first few bytes.
  init?(_ reading: Reading) throws {
    let size = try reading.size()
    guard let first = try Box(at: 0, in: reading), first.kind == "ftyp" else { return nil }
    var at = first.end, header: Header?, index: Index?
    while at < size, let box = try Box(at: at, in: reading) {
      switch box.kind {
      case "moov":
        guard let found = try Header(reading.bytes(at: box.body, count: box.end - box.body)) else { return nil }
        header = found
      case "sidx": index = Index(try reading.bytes(at: box.body, count: box.end - box.body), end: box.end)
      // Sound before any header, or sound in one piece: not this kind.
      case "mdat": return nil
      case "moof":
        guard let header else { return nil }
        try self.init(header, index: index, from: at, size: size, reading)
        return
      default: break
      }
      at = box.end
    }
    return nil
  }

  private init(_ header: Header, index: Index?, from first: Int, size: Int, _ reading: Reading) throws {
    compressed = header.compressed
    decoded = header.decoded
    track = header.track
    defaultSize = header.defaultSize
    let rate = header.decoded.sampleRate
    delay = Int((Double(header.delay) / Double(header.timescale) * rate).rounded())
    if let index {
      var at = index.first, ticks = 0
      func frame(_ ticks: Int) -> Int { Int((Double(ticks) / Double(index.timescale) * rate).rounded()) }
      for entry in index.entries where at < size {
        let start = frame(ticks)
        ticks += entry.ticks
        segments.append(Segment(offset: at, size: entry.size, start: start, frames: frame(ticks) - start))
        at += entry.size
      }
    } else {
      // Without an index the fragments have to be counted, each of which has to be there for it.
      var found: [Segment] = [], at = first, start = 0
      while at < size, let box = try Box(at: at, in: reading) {
        guard box.kind == "moof" else {
          at = box.end
          continue
        }
        let end = try Box(at: box.end, in: reading)?.end ?? box.end
        let count = try packets(in: Segment(offset: at, size: end - at, start: start, frames: 0), reading).ranges.count
        found.append(Segment(offset: at, size: end - at, start: start, frames: count * framesPerPacket))
        start += count * framesPerPacket
        at = end
      }
      segments = found
    }
  }

  /// Reads only the headers in the segment, not the sound.
  func packets(in segment: Segment, _ reading: Reading) throws -> Packets {
    var packets = Packets(), at = segment.offset
    while at < segment.offset + segment.size, let box = try Box(at: at, in: reading) {
      if box.kind == "moof" {
        let data = try reading.bytes(at: box.body, count: box.end - box.body)
        for traf in Box.all(in: data) where traf.kind == "traf" { add(data[traf.range], moof: at, to: &packets) }
      }
      at = box.end
    }
    return packets
  }

  private func add(_ traf: Data, moof: Int, to packets: inout Packets) {
    var base = moof, size = defaultSize, next: Int?
    for box in Box.all(in: traf) {
      var fields = Fields(traf[box.range])
      let flags = fields.number(4) & 0xFF_FFFF
      if box.kind == "tfhd" {
        guard fields.number(4) == Int(track) else { return }
        if flags & 0x1 != 0 { base = fields.number(8) }
        if flags & 0x2 != 0 { _ = fields.number(4) }
        if flags & 0x8 != 0 { _ = fields.number(4) }
        if flags & 0x10 != 0 { size = fields.number(4) }
      } else if box.kind == "trun" {
        let count = fields.number(4)
        if flags & 0x1 != 0 { next = base + Int(Int32(truncatingIfNeeded: fields.number(4))) }
        if flags & 0x4 != 0 { _ = fields.number(4) }
        var at = next ?? base
        for _ in 0..<count {
          guard !fields.isOver || flags & 0xF00 == 0 else { break }
          if flags & 0x100 != 0 { _ = fields.number(4) }
          let length = flags & 0x200 != 0 ? fields.number(4) : size
          if flags & 0x400 != 0 { _ = fields.number(4) }
          if flags & 0x800 != 0 { _ = fields.number(4) }
          packets.ranges.append(at..<at + length)
          at += length
        }
        next = at
      }
    }
  }

  // MARK: The parts of the file

  private struct Box {
    let kind: String
    let body: Int
    let end: Int
    var range: Range<Int> { body..<end }

    /// Nil at the end, and for what is no box.
    init?(at offset: Int, in reading: Reading) throws {
      let head = try reading.bytes(at: offset, count: 16)
      self.init(head, at: head.startIndex, offset: offset)
      guard end > offset else { return nil }
    }

    private init?(_ data: Data, at index: Int, offset: Int) {
      guard data.endIndex - index >= 8 else { return nil }
      var fields = Fields(data[index...])
      var size = fields.number(4), header = 8
      kind = String(decoding: data[index + 4..<index + 8], as: UTF8.self)
      if size == 1 {
        _ = fields.number(4)
        size = fields.number(8)
        header = 16
      }
      guard size >= header, size < Int.max / 2 else { return nil }
      body = offset + header
      end = offset + size
    }

    static func all(in data: Data) -> [Box] {
      var boxes: [Box] = [], at = data.startIndex
      while let box = Box(data, at: at, offset: at), box.end <= data.endIndex {
        boxes.append(box)
        at = box.end
      }
      return boxes
    }

    static func find(_ path: String..., in data: Data) -> Data? {
      path.reduce(data) { part, kind in
        part.flatMap { data in all(in: data).first { $0.kind == kind }.map { data[$0.range] } }
      }
    }
  }

  /// Big-endian numbers, one after another. Beyond the end they are 0.
  private struct Fields {
    private let data: Data
    private var at: Int

    init(_ data: Data) {
      self.data = data
      at = data.startIndex
    }

    var isOver: Bool { at >= data.endIndex }

    mutating func number(_ bytes: Int) -> Int {
      defer { at += bytes }
      guard at + bytes <= data.endIndex else { return 0 }
      return Int(truncatingIfNeeded: data[at..<at + bytes].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }

    mutating func skip(_ bytes: Int) { at += bytes }
  }

  private struct Index {
    let timescale: Int
    let first: Int
    var entries: [(size: Int, ticks: Int)] = []

    /// Nil for an index of indexes, which nobody uses for sound.
    init?(_ data: Data, end: Int) {
      var fields = Fields(data)
      let isLong = fields.number(4) >> 24 != 0
      fields.skip(4)
      timescale = fields.number(4)
      fields.skip(isLong ? 8 : 4)
      first = end + fields.number(isLong ? 8 : 4)
      fields.skip(2)
      for _ in 0..<fields.number(2) {
        let size = fields.number(4)
        guard size >> 31 == 0 else { return nil }
        entries.append((size, fields.number(4)))
        fields.skip(4)
      }
      guard timescale > 0, !entries.isEmpty else { return nil }
    }
  }

  private struct Header {
    let compressed: AVAudioFormat
    let decoded: AVAudioFormat
    let track: UInt32
    let timescale: Int
    let delay: Int
    let defaultSize: Int

    /// Nil when the file is not in fragments, or its sound is not AAC.
    init?(_ moov: Data) throws {
      guard let extends = Box.find("mvex", "trex", in: moov) else { return nil }
      let sound = Box.all(in: moov).filter { $0.kind == "trak" }.map { moov[$0.range] }
        .first { trak in
          Box.find("mdia", "hdlr", in: trak).map { $0.dropFirst(8).prefix(4).elementsEqual("soun".utf8) } ?? false
        }
      guard let trak = sound, let head = Box.find("tkhd", in: trak), let media = Box.find("mdia", "mdhd", in: trak),
        let descriptions = Box.find("mdia", "minf", "stbl", "stsd", in: trak),
        let entry = Box.all(in: descriptions.dropFirst(8)).first, entry.kind == "mp4a"
      else { return nil }

      var fields = Fields(head)
      fields.skip(fields.number(1) == 1 ? 19 : 11)
      track = UInt32(truncatingIfNeeded: fields.number(4))
      fields = Fields(media)
      fields.skip(fields.number(1) == 1 ? 19 : 11)
      timescale = fields.number(4)
      fields = Fields(extends)
      fields.skip(16)
      defaultSize = fields.number(4)

      var delay = 0
      if let edits = Box.find("edts", "elst", in: trak) {
        fields = Fields(edits)
        let isLong = fields.number(1) == 1
        fields.skip(3)
        for _ in 0..<fields.number(4) {
          fields.skip(isLong ? 8 : 4)
          let time = fields.number(isLong ? 8 : 4)
          fields.skip(4)
          // -1 is an empty edit: silence, which a song on its own has no use for.
          if time != (isLong ? -1 : 0xFFFF_FFFF) {
            delay = time
            break
          }
        }
      }
      self.delay = delay

      let description = descriptions[entry.range]
      // A sound description of QuickTime's first version is longer.
      let isOld = description.dropFirst(8).prefix(2).elementsEqual([0, 1])
      guard let box = Box.find("esds", in: description.dropFirst(isOld ? 44 : 28)), timescale > 0,
        let format = Self.format(Data(box.dropFirst(4)))
      else { return nil }
      compressed = format
      guard format.channelCount <= 2,
        let decoded = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: format.channelCount)
      else { return nil }
      self.decoded = decoded
    }

    /// What the decoder says itself about the sound. With the high frequencies or the second channel coded apart, the
    /// file's own numbers are only half of it.
    private static func format(_ cookie: Data) -> AVAudioFormat? {
      cookie.withUnsafeBytes { bytes in
        guard let start = bytes.baseAddress else { return nil }
        var sound = AudioStreamBasicDescription()
        sound.mFormatID = kAudioFormatMPEG4AAC
        var info = AudioFormatInfo(mASBD: sound, mMagicCookie: start, mMagicCookieSize: UInt32(bytes.count))
        let size = UInt32(MemoryLayout<AudioFormatInfo>.size)
        var found: UInt32 = 0
        guard AudioFormatGetPropertyInfo(kAudioFormatProperty_FormatList, size, &info, &found) == noErr, found > 0 else {
          return nil
        }
        // The best one is the first.
        var formats = [AudioFormatListItem](
          repeating: AudioFormatListItem(), count: Int(found) / MemoryLayout<AudioFormatListItem>.stride)
        guard AudioFormatGetProperty(kAudioFormatProperty_FormatList, size, &info, &found, &formats) == noErr,
          var best = formats.first?.mASBD, let format = AVAudioFormat(streamDescription: &best)
        else { return nil }
        format.magicCookie = cookie
        return format
      }
    }
  }
}
