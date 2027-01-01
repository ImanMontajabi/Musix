import AVFAudio
import Foundation
import os

/// Plays songs, from files and while they come down, one after another without a gap or overlapping.
///
/// It knows the song that plays and the one after it. Which those are, and what happens when neither is left, is the
/// queue's business: it hears through `events`.
public actor AudioEngine {
  public struct Song: Sendable, Equatable {
    /// One playing of a song: the same song twice in a row is two of these.
    public let id: UUID
    public let source: Source
    /// What the samples are multiplied by, 1 for no change.
    public let gain: Float

    public init(id: UUID = UUID(), _ source: Source, gain: Float = 1) {
      self.id = id
      self.source = source
      self.gain = gain
    }

    public init(id: UUID = UUID(), file: URL, gain: Float = 1) { self.init(id: id, .file(file), gain: gain) }

    public enum Source: Sendable, Equatable {
      case file(URL)
      case stream(SongStream)

      public static func == (a: Source, b: Source) -> Bool {
        switch (a, b) {
        case (.file(let a), .file(let b)): a == b
        case (.stream(let a), .stream(let b)): a === b
        default: false
        }
      }
    }
  }

  public enum Event: Sendable, Equatable {
    /// The song after the one that was playing has taken over.
    case advanced(to: UUID)
    /// The last song is over, and nothing was to follow it.
    case ended
    /// This song cannot be played. If it was the next one, the one before it plays on. Otherwise it has broken off,
    /// and `StreamError` says why.
    case failed(UUID, StreamError?)
    /// It has to wait for more of the song to come, or no longer has to.
    case waiting(Bool)
    /// What it was playing to went away, and it has paused.
    case outputLost
    /// There is nothing to play to. It has paused.
    case noOutput
  }

  public struct Status: Sendable, Equatable {
    public var song: UUID?
    /// In seconds.
    public var position: Double = 0
    public var length: Double = 0
    public var isPlaying = false
    /// It is to play, and plays as soon as more of the song has come.
    public var isWaiting = false
    /// How much of the song is on this Mac, from 0 to 1.
    public var arrived = 1.0

    public init(
      song: UUID? = nil, position: Double = 0, length: Double = 0, isPlaying: Bool = false, isWaiting: Bool = false
    ) {
      self.isWaiting = isWaiting
      self.song = song
      self.position = position
      self.length = length
      self.isPlaying = isPlaying
    }
  }

  enum Problem: Error { case unsupported, noOutput }

  /// In seconds: how much is decoded ahead, and how often that is looked after.
  static let ahead = 3.0
  private static let chunk = 0.5
  private static let pace = 0.5
  private static let fadePace = 0.02
  private static let waitingPace = 0.05
  /// How much of a stream has to be there to start with it, and to go on after it ran dry.
  private static let enough = 1.0
  private static let enoughAgain = 2.5

  public nonisolated let events: AsyncStream<Event>
  private let report: AsyncStream<Event>.Continuation
  private let log = Logger(subsystem: "Musix", category: "audio")

  /// A song on a deck. The next one follows on the same deck when it is to start without a gap.
  private struct Stretch {
    let song: Song
    let length: Double
    /// The deck's frame at which this stretch starts, and where in the song that is.
    let start: AVAudioFramePosition
    let offset: Double
    /// Seconds of the song in a second of playing.
    let speed: Double
  }

  private struct Lane {
    var stretches: [Stretch] = []
    var feed: (any SongFeed)?
    /// Why the song breaks off where its sound ends.
    var failure: StreamError?
    /// The deck's frame up to which something is scheduled.
    var scheduled: AVAudioFramePosition = 0
    /// Where the deck was when it was last asked. A paused player does not say.
    var frame: AVAudioFramePosition = 0
  }

  private let chain: SignalChain
  private let isOffline: Bool
  private var lanes = [Lane(), Lane()]
  private var active = 0
  private var next: Song?
  /// The next song is on a deck already, so a change of plan means starting the current one again where it is.
  private var isNextScheduled = false
  private var fade: (length: Double, isRunning: Bool)?
  private var isPlaying = false
  /// How many seconds of sound the active deck needs before it starts, when it has to wait for them.
  private var waiting: Double?
  private var ticker: Task<Void, Never>?
  private var observer: Task<Void, Never>?
  private var output: AudioOutput?
  /// Held for as long as the output is this one.
  private var portWatcher: AnyObject?

  private var crossfade = 0.0
  private var tempo = Tempo.asRecorded
  private var pausesWhenOutputIsLost = false

  /// False on a machine that cannot play anything, like some build servers.
  public static var hasOutput: Bool { AudioOutput.current != nil }

  public init() {
    (events, report) = AsyncStream.makeStream()
    chain = SignalChain()
    isOffline = false
  }

  /// Renders into memory instead of playing. For tests.
  init(offline format: AVAudioFormat) throws {
    (events, report) = AsyncStream.makeStream()
    chain = SignalChain()
    isOffline = true
    try chain.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
    try chain.connect(format)
  }

  // MARK: What the queue asks for

  /// Starts `song`, in place of whatever was playing. Throws when it cannot be read.
  public func load(_ song: Song, at position: Double = 0, playing: Bool = true) throws {
    stopDecks()
    next = nil
    try startEngineIfNeeded()
    try place(song, at: position)
    if playing { try resume() }
  }

  /// What follows the current song, or nil for nothing. Can change until the moment it starts.
  public func setNext(_ song: Song?) {
    guard song != next else { return }
    next = song
    if isNextScheduled { replan() }
    step()
  }

  public func play() throws {
    guard !isPlaying, current != nil else { return }
    try resume()
  }

  public func pause() {
    guard isPlaying else { return }
    _ = frames(on: 0)
    _ = frames(on: 1)
    isPlaying = false
    ticker?.cancel()
    for deck in decks { deck.player.pause() }
    // An engine that runs with nothing to play keeps the output device, and some CPU, busy.
    chain.engine.pause()
  }

  public func stop() {
    stopDecks()
    next = nil
    isPlaying = false
    ticker?.cancel()
    chain.engine.stop()
  }

  public func seek(to position: Double) throws {
    guard let current else { return }
    try restart(current.song, at: position)
  }

  /// From 0 to 1.
  public func setVolume(_ volume: Float) { chain.engine.mainMixerNode.outputVolume = min(max(0, volume), 1) }

  /// For how many seconds one song overlaps the next, 0 for a change without a gap.
  public func setCrossfade(_ seconds: Double) {
    guard seconds != crossfade else { return }
    crossfade = max(0, seconds)
    if isNextScheduled, fade?.isRunning != true { replan() }
  }

  /// Applies to every song from now on, the current one included.
  public func setTempo(_ tempo: Tempo) throws {
    guard tempo != self.tempo else { return }
    let place = current.map { ($0.song, status.position) }
    self.tempo = tempo
    if let (song, position) = place { try restart(song, at: position) }
  }

  /// Whether to pause when headphones are unplugged or go out of reach, rather than go on through the speakers.
  public func setPausesWhenOutputIsLost(_ pauses: Bool) { pausesWhenOutputIsLost = pauses }

  public var status: Status {
    guard let current else { return Status() }
    let position = current.offset + Double(frames(on: active) - current.start) / rate * current.speed
    var status = Status(
      song: current.song.id, position: min(max(0, position), current.length), length: current.length,
      isPlaying: isPlaying, isWaiting: isPlaying && waiting != nil)
    if case .stream(let stream) = current.song.source { status.arrived = stream.portion }
    return status
  }

  // MARK: Decks

  private var decks: [SignalChain.Deck] { [chain.decks.0, chain.decks.1] }
  private var rate: Double { chain.format?.sampleRate ?? 48_000 }

  /// What is heard on the active deck.
  private var current: Stretch? {
    let frame = frames(on: active)
    return lanes[active].stretches.last { $0.start <= frame } ?? lanes[active].stretches.first
  }

  private func frames(on index: Int) -> AVAudioFramePosition {
    let player = decks[index].player
    // Asking with a time that is not valid raises an exception, which ends the app.
    if player.isPlaying, let node = player.lastRenderTime, node.isSampleTimeValid,
      let time = player.playerTime(forNodeTime: node), time.isSampleTimeValid
    {
      // Never back: right after a start the player reports a moment before its first frame.
      lanes[index].frame = max(lanes[index].frame, time.sampleTime)
    }
    return min(lanes[index].frame, max(lanes[index].scheduled, 0))
  }

  private func stopDecks() {
    for index in lanes.indices { clear(index) }
    fade = nil
    isNextScheduled = false
    wait(nil)
  }

  private func clear(_ index: Int) {
    decks[index].player.stop()
    decks[index].fade.outputVolume = 1
    lanes[index] = Lane()
  }

  /// Puts `song` on the active deck, which must be empty.
  private func place(_ song: Song, at position: Double) throws {
    do { try append(song, at: position, to: active) } catch {
      log.error("cannot read a song: \(error, privacy: .public)")
      throw error
    }
    topUp(active)
    wait(isReady(active, for: Self.enough) ? nil : Self.enough)
  }

  private func append(_ song: Song, at position: Double, to index: Int) throws {
    guard let format = chain.format else { throw Problem.noOutput }
    let feed: any SongFeed, offset: Double
    switch song.source {
    case .file(let url):
      let reader = try SongReader(url, format: format, gain: song.gain, tempo: tempo)
      offset = min(max(0, position), reader.length)
      if offset > 0 { try reader.seek(to: offset) }
      feed = reader
    case .stream(let stream):
      offset = min(max(0, position), stream.length)
      feed = SongDecoder(
        stream, format: format, gain: song.gain, tempo: tempo, at: offset, chunk: AVAudioFrameCount(Self.chunk * rate))
    }
    lanes[index].feed = feed
    lanes[index].failure = nil
    lanes[index].stretches.append(
      Stretch(song: song, length: feed.length, start: lanes[index].scheduled, offset: offset, speed: tempo.speed))
  }

  /// Starts the deck again with `song` at `position`, and whatever was to follow it still to come.
  private func restart(_ song: Song, at position: Double) throws {
    let wasPlaying = isPlaying
    stopDecks()
    try place(song, at: position)
    if wasPlaying {
      try startDeck()
      schedule()
    }
  }

  /// Unless it has nothing to play yet: a player that runs without sound counts the time all the same.
  private func startDeck() throws {
    if waiting == nil { try decks[active].player.playAudio() }
  }

  /// True when that many seconds of sound are on the deck, or all there is.
  private func isReady(_ index: Int, for seconds: Double) -> Bool {
    lanes[index].feed == nil || Double(lanes[index].scheduled - frames(on: index)) >= seconds * rate
  }

  private func wait(_ seconds: Double?) {
    let was = waiting != nil
    waiting = seconds
    if was != (seconds != nil) { report.yield(.waiting(seconds != nil)) }
  }

  /// The stream has not kept up. The deck starts anew where the sound ended, once there is more of it.
  private func runDry() {
    guard let now = current else { return }
    log.info("the stream ran dry")
    let played = Double(lanes[active].scheduled - now.start) / rate * now.speed
    if fade != nil {
      clear(1 - active)
      fade = nil
      isNextScheduled = false
    }
    decks[active].player.stop()
    decks[active].fade.outputVolume = 1
    lanes[active].frame = 0
    lanes[active].scheduled = 0
    lanes[active].stretches = [
      Stretch(song: now.song, length: now.length, start: 0, offset: now.offset + played, speed: now.speed)
    ]
    wait(Self.enoughAgain)
  }

  /// The next song is on a deck already and should not be.
  private func replan() {
    guard let current else { return }
    if fade != nil, fade?.isRunning == false {
      clear(1 - active)
      fade = nil
      isNextScheduled = false
      return
    }
    guard fade == nil else { return }
    try? restart(current.song, at: status.position)
  }

  /// Keeps `ahead` seconds decoded on a deck, going on into the next song when it starts without a gap.
  private func topUp(_ index: Int) {
    let goal = frames(on: index) + AVAudioFramePosition(Self.ahead * rate)
    while lanes[index].scheduled < goal {
      do {
        switch try lanes[index].feed?.next(AVAudioFrameCount(Self.chunk * rate)) {
        case .sound(let buffer):
          decks[index].player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
          lanes[index].scheduled += AVAudioFramePosition(buffer.frameLength)
          continue
        case .waiting: return
        case .broken(let error):
          log.error("a stream broke off: \(error, privacy: .public)")
          lanes[index].failure = error as? StreamError ?? .notStreamable
        case .over, nil: break
        }
      } catch {
        // A file that breaks off in the middle ends there.
        log.error("a song could not be read to its end: \(error, privacy: .public)")
      }
      lanes[index].feed = nil
      guard lanes[index].failure == nil else { return }
      // The song is all there. Also when that was so before anybody knew what comes next.
      guard index == active, fade == nil, !isNextScheduled, let next, !overlaps else { return }
      do {
        try append(next, at: 0, to: index)
        isNextScheduled = true
      } catch { dropNext() }
    }
  }

  private func dropNext() {
    guard let next else { return }
    log.error("the next song cannot be read")
    self.next = nil
    report.yield(.failed(next.id, nil))
  }

  // MARK: From one song to the next

  /// A song shorter than two overlaps would be mostly overlap.
  private var overlaps: Bool {
    guard crossfade > 0, let current = lanes[active].stretches.last else { return false }
    return current.length / current.speed >= crossfade * 2
  }

  /// Everything that has to happen while playing. Called often enough that none of it is late.
  private func step() {
    guard let before = lanes[active].stretches.first else { return }
    advanceCrossfade()
    for index in lanes.indices where !lanes[index].stretches.isEmpty { topUp(index) }
    if let needed = waiting, isReady(active, for: needed) {
      wait(nil)
      try? decks[active].player.playAudio()
    }

    // The deck has reached the song that was put right behind the other.
    if let now = current, now.song.id != before.song.id, lanes[active].stretches.count > 1 {
      lanes[active].stretches.removeFirst()
      took(over: now.song)
    }
    guard waiting == nil, frames(on: active) >= lanes[active].scheduled else { return }
    if lanes[active].feed != nil { return runDry() }
    if let failure = lanes[active].failure, let now = current { return breakOff(now.song, failure) }
    // An overlap that has not begun by now will not: the next song was not there in time.
    guard !isNextScheduled || fade?.isRunning == false else { return }
    finish()
  }

  private func breakOff(_ song: Song, _ failure: StreamError) {
    next = nil
    endPlaying()
    report.yield(.failed(song.id, failure))
  }

  private func took(over song: Song) {
    next = nil
    isNextScheduled = false
    report.yield(.advanced(to: song.id))
  }

  private func finish() {
    // The next one was named too late to follow without a gap. Late is still better than never.
    if let next {
      stopDecks()
      do {
        try place(next, at: 0)
        if isPlaying { try startDeck() }
        took(over: next)
        return
      } catch { dropNext() }
    }
    endPlaying()
    report.yield(.ended)
  }

  private func endPlaying() {
    stopDecks()
    isPlaying = false
    ticker?.cancel()
    if !isOffline { chain.engine.pause() }
  }

  private func advanceCrossfade() {
    if fade == nil, overlaps, let next, !isNextScheduled, remaining <= crossfade + 1.5 {
      do {
        try append(next, at: 0, to: 1 - active)
        decks[1 - active].fade.outputVolume = 0
        topUp(1 - active)
        fade = (crossfade, false)
        isNextScheduled = true
      } catch { dropNext() }
    }
    guard let fade else { return }
    if !fade.isRunning, remaining <= fade.length, isPlaying, isReady(1 - active, for: Self.enough) {
      // From here on the next song is the current one, and this one only fades away.
      self.fade = (max(0.2, remaining), true)
      active = 1 - active
      // If it does not start, the song before it is over all the same, and `step` goes on from there.
      try? decks[active].player.playAudio()
      took(over: lanes[active].stretches[0].song)
    }
    guard let fade = self.fade, fade.isRunning else { return }
    let progress = min(1, Double(frames(on: active)) / rate / fade.length)
    // Equal power: two straight ramps would dip in the middle, where both songs are at half volume.
    decks[active].fade.outputVolume = Float(sin(progress * .pi / 2))
    decks[1 - active].fade.outputVolume = Float(cos(progress * .pi / 2))
    if progress >= 1 {
      clear(1 - active)
      self.fade = nil
    }
  }

  /// How long the song that is heard still plays, in seconds.
  private var remaining: Double { (status.length - status.position) / (current?.speed ?? 1) }

  // MARK: Running

  private func resume() throws {
    try startEngineIfNeeded()
    try startDeck()
    if fade?.isRunning == true { try decks[1 - active].player.playAudio() }
    isPlaying = true
    schedule()
  }

  private func schedule() {
    guard !isOffline else { return }
    ticker?.cancel()
    ticker = Task { [weak self] in
      while !Task.isCancelled, let wait = await self?.tick() { try? await Task.sleep(for: .seconds(wait)) }
    }
  }

  /// Nil when there is nothing more to look after.
  private func tick() -> Double? {
    guard isPlaying else { return nil }
    step()
    guard isPlaying else { return nil }
    if waiting != nil { return Self.waitingPace }
    if fade?.isRunning == true { return Self.fadePace }
    // The change to another song, and the start of an overlap, are met when they happen.
    let dry = Double(lanes[active].scheduled - frames(on: active)) / rate
    let moments = [remaining, overlaps ? remaining - crossfade : .infinity, dry].filter { $0 > 0 }
    return max(0.01, min(Self.pace, moments.min() ?? Self.pace))
  }

  private func startEngineIfNeeded() throws {
    guard !chain.engine.isRunning else { return }
    if !isOffline {
      watchOutput()
      let now = AudioOutput.current
      // The first start, or the output changed while the engine was not running.
      if now != output || chain.format != outputFormat { try adopt(now) }
    }
    do { try chain.engine.start() } catch {
      log.error("the engine does not start: \(error, privacy: .public)")
      report.yield(.noOutput)
      throw error
    }
  }

  private var outputFormat: AVAudioFormat {
    SignalChain.format(for: chain.engine.outputNode.outputFormat(forBus: 0))
  }

  // MARK: The output

  private func watchOutput() {
    guard observer == nil else { return }
    let changes = NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange)
      .map { _ in () }
    observer = Task { [weak self] in
      for await _ in changes { await self?.outputChanged() }
    }
  }

  /// The engine has stopped by itself: another output, or the same one in another format.
  private func outputChanged() async {
    guard !chain.engine.isRunning else { return }
    let old = output, wasPlaying = isPlaying
    pause()
    // Going out of reach is two events, the change to another output and the old one vanishing. Waiting for the
    // second before going on is what keeps the music from bursting out of the speakers.
    if wasPlaying, pausesWhenOutputIsLost, let old, AudioOutput.current != old {
      for _ in 0..<5 where old.isPresent { try? await Task.sleep(for: .milliseconds(100)) }
      if !old.isPresent {
        log.info("\(old.name, privacy: .public) went away: paused")
        report.yield(.outputLost)
        try? adopt(AudioOutput.current)
        return
      }
    }
    guard !isPlaying else { return }
    do {
      try adopt(AudioOutput.current)
      if wasPlaying { try resume() }
    } catch { report.yield(.noOutput) }
  }

  /// Rewires for the output there is now, and puts the song back where it was.
  private func adopt(_ now: AudioOutput?) throws {
    log.info("output: \(now?.name ?? "none", privacy: .public)")
    use(now)
    try rebuild(outputFormat)
  }

  private func use(_ now: AudioOutput?) {
    output = now
    portWatcher = now?.watchPort { [weak self] in Task { await self?.portChanged() } }
  }

  /// Headphones pulled out of a jack that the speakers share: the same device, and the engine runs on.
  private func portChanged() {
    guard let old = output, let now = AudioOutput.current, now.id == old.id, now.port != old.port else { return }
    let isLost = !old.isPresent
    log.info("output: \(now.name, privacy: .public) changed its connector")
    use(now)
    guard isLost, isPlaying, pausesWhenOutputIsLost else { return }
    pause()
    report.yield(.outputLost)
  }

  func rebuild(_ format: AVAudioFormat) throws {
    guard format != chain.format else { return }
    let place = current.map { ($0.song, status.position) }
    stopDecks()
    chain.engine.stop()
    try chain.connect(format)
    if let (song, position) = place { try self.place(song, at: position) }
  }

  // MARK: Tests

  /// Renders the next `frames`, as if that much time had passed, and returns left and right.
  func render(_ frames: Int) throws -> [[Float]] {
    var result: [[Float]] = [[], []]
    let size: AVAudioFrameCount = 960
    let buffer = AVAudioPCMBuffer(pcmFormat: chain.engine.manualRenderingFormat, frameCapacity: size)!
    while result[0].count < frames {
      if isPlaying { step() }
      let count = min(size, AVAudioFrameCount(frames - result[0].count))
      guard try chain.engine.renderOffline(count, to: buffer) == .success else { throw Problem.unsupported }
      for channel in 0..<2 {
        result[channel] += UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength))
      }
    }
    if isPlaying { step() }
    return result
  }

  func withChain<R: Sendable>(_ body: @Sendable (isolated AudioEngine, SignalChain) throws -> R) rethrows -> R {
    try body(self, chain)
  }
}
