import Foundation
import MusixKit
import Observation

/// What the player needs of the audio engine. The tests have one that makes no sound.
nonisolated protocol SoundEngine: Sendable {
  var events: AsyncStream<AudioEngine.Event> { get }
  var status: AudioEngine.Status { get async }
  func load(_ song: AudioEngine.Song, at position: Double, playing: Bool) async throws
  func setNext(_ song: AudioEngine.Song?) async
  func play() async throws
  func pause() async
  func stop() async
  func seek(to position: Double) async throws
  func setVolume(_ volume: Float) async
  func setCrossfade(_ seconds: Double) async
  func setPausesWhenOutputIsLost(_ pauses: Bool) async
}

extension AudioEngine: SoundEngine {}

/// The queue and the buttons that act on it. The engine makes the sound; this decides what it plays.
@MainActor @Observable
final class Player {
  enum Phase: Equatable { case stopped, loading, playing, paused }

  private(set) var queue = PlayQueue()
  private(set) var phase = Phase.stopped
  /// In seconds.
  private(set) var position = 0.0
  private(set) var length = 0.0
  /// It is to play, and has to wait for more of the song to come.
  private(set) var isWaiting = false
  /// How much of the song is on this Mac, from 0 to 1.
  private(set) var arrived = 1.0
  /// Counts the seeks. In between, the position is only the passing of time.
  private(set) var jumps = 0
  /// Counts the songs that have begun, the same one again included.
  private(set) var beginnings = 0
  /// What the person should know about, until it is dismissed or a song plays.
  var problem: String?

  private(set) var settings: Settings

  var current: Track? { queue.current }
  var isPlaying: Bool { phase == .playing || (phase == .loading && wantsToPlay) }

  private let engine: any SoundEngine
  private let files: any SongFiles
  private let library: LibraryModel
  private let settingsFile: SettingsFile

  /// The playing under way, and the one the engine has been given for after it.
  @ObservationIgnored private var playing: UUID?
  @ObservationIgnored private var planned: (id: UUID, track: Track)?
  @ObservationIgnored private var savingSettings: Task<Void, Never>?
  @ObservationIgnored private var wantsToPlay = false
  @ObservationIgnored private var isRecorded = false
  @ObservationIgnored private var failures = 0
  /// Taken up again once after it broke off, and not a second time.
  @ObservationIgnored private var restarted: Track?
  @ObservationIgnored private var noticing: Task<Void, Never>?
  @ObservationIgnored private var starting: Task<Void, Never>?
  @ObservationIgnored private var planning: Task<Void, Never>?
  @ObservationIgnored private var clock: Task<Void, Never>?
  @ObservationIgnored private var listener: Task<Void, Never>?

  init(engine: any SoundEngine, files: any SongFiles, library: LibraryModel, settingsFile: SettingsFile) {
    self.engine = engine
    self.files = files
    self.library = library
    self.settingsFile = settingsFile
    settings = Settings()
  }

  /// Takes up the queue and the settings from last time, paused. After the library has been opened.
  func restore() async {
    settings = settingsFile.load()
    await engine.setVolume(Float(settings.volume))
    await engine.setCrossfade(settings.crossfade)
    await engine.setPausesWhenOutputIsLost(settings.pausesWhenOutputIsLost)
    queue.repeats = settings.repeats
    let saved = library.library.queue
    queue.replace(with: saved.tracks, at: saved.index ?? 0)
    queue.setShuffled(settings.isShuffled)
    if queue.current != nil {
      phase = .paused
      length = queue.current?.length ?? 0
      // 0.19.x could save a place beyond the end.
      position = length > 0 && saved.position >= length ? 0 : saved.position
    }
    listener = Task { [weak self, events = engine.events] in
      for await event in events { self?.handle(event) }
    }
  }

  // MARK: Buttons

  func play(_ tracks: [Track], at index: Int = 0) {
    guard !tracks.isEmpty else { return }
    queue.replace(with: tracks, at: index)
    failures = 0
    start(at: 0)
  }

  /// A queue from another device, at the place where it was left and not playing.
  func takeUp(_ tracks: [Track], at index: Int, position: Double) {
    guard !tracks.isEmpty else { return }
    queue.replace(with: tracks, at: index)
    failures = 0
    park()
    self.position = length > 0 && position >= length ? 0 : position
    savePlace()
  }

  func playNext(_ tracks: [Track]) {
    queue.insertNext(tracks)
    queueChanged()
  }

  func addToQueue(_ tracks: [Track]) {
    queue.append(tracks)
    queueChanged()
  }

  func select(_ index: Int) {
    queue.select(index)
    failures = 0
    start(at: 0)
  }

  func removeFromQueue(_ index: Int) {
    let wasCurrent = index == queue.index
    queue.remove(at: index)
    guard wasCurrent else { return queueChanged() }
    if queue.current == nil { stop() } else if isPlaying { start(at: 0) } else { park() }
  }

  func toggle() { isPlaying ? pause() : play() }

  func play() {
    guard queue.current != nil, !isPlaying else { return }
    wantsToPlay = true
    if phase == .loading { return }
    // Nothing is loaded after a start of the app, and after the last song.
    guard playing != nil else { return start(at: position) }
    phase = .playing
    Task {
      do {
        try await engine.play()
        record()
        watch()
      } catch { fail(error) }
    }
  }

  func pause() {
    guard isPlaying else { return }
    wantsToPlay = false
    if phase == .playing { phase = .paused }
    clock?.cancel()
    Task {
      await engine.pause()
      await refresh()
      savePlace()
    }
  }

  func next() {
    guard let index = queue.nextIndex else { return }
    queue.select(index)
    failures = 0
    moveOn()
  }

  /// Back to the start of the song, or to the one before when it has only just begun.
  func previous() {
    guard queue.current != nil else { return }
    guard position <= 3, let index = queue.previousIndex else { return seek(to: 0) }
    queue.select(index)
    failures = 0
    moveOn()
  }

  func seek(to position: Double) {
    self.position = min(max(0, position), length)
    jumps += 1
    guard playing != nil else { return savePlace() }
    Task {
      do { try await engine.seek(to: self.position) } catch { fail(error) }
      await refresh()
      savePlace()
    }
  }

  /// Something has been learned about songs that are lined up: a cover, a length.
  func update(_ body: (inout Track) -> Void) {
    let before = queue
    queue.update(body)
    guard queue != before else { return }
    // The same songs as before, so what is loaded stays loaded.
    if var track = planned?.track {
      body(&track)
      planned?.track = track
    }
    if length == 0 { length = queue.current?.length ?? 0 }
    savePlace()
  }

  var canGoNext: Bool { queue.nextIndex != nil }

  // MARK: Settings

  func setVolume(_ volume: Double) {
    change { $0.volume = min(max(0, volume), 1) }
    Task { await engine.setVolume(Float(settings.volume)) }
  }

  func setShuffled(_ shuffled: Bool) {
    queue.setShuffled(shuffled)
    change { $0.isShuffled = shuffled }
    queueChanged()
  }

  func setRepeats(_ repeats: PlayQueue.Repeats) {
    queue.repeats = repeats
    change { $0.repeats = repeats }
    queueChanged()
  }

  func setCrossfade(_ seconds: Double) {
    change { $0.crossfade = min(max(0, seconds), 12) }
    Task { await engine.setCrossfade(settings.crossfade) }
  }

  func setPausesWhenOutputIsLost(_ pauses: Bool) {
    change { $0.pausesWhenOutputIsLost = pauses }
    Task { await engine.setPausesWhenOutputIsLost(pauses) }
  }

  private func change(_ body: (inout Settings) -> Void) {
    body(&settings)
    // Dragging the volume changes it many times a second.
    guard savingSettings == nil else { return }
    savingSettings = Task {
      try? await Task.sleep(for: .milliseconds(500))
      saveSettings()
    }
  }

  private func saveSettings() {
    guard savingSettings != nil else { return }
    savingSettings = nil
    do { try settingsFile.save(settings) } catch {
      problem = String(localized: "Couldn’t save your settings: \(error.localizedDescription)")
    }
  }

  // MARK: One song

  private func moveOn() {
    if isPlaying { start(at: 0) } else { park() }
  }

  /// Shows the current song at its beginning without loading it.
  private func park() {
    beginnings += 1
    starting?.cancel()
    planning?.cancel()
    clock?.cancel()
    playing = nil
    planned = nil
    phase = .paused
    position = 0
    length = queue.current?.length ?? 0
    Task { await engine.stop() }
    savePlace()
  }

  private func stop() {
    park()
    phase = .stopped
    length = 0
  }

  private func start(at position: Double) {
    guard let track = queue.current else { return }
    beginnings += 1
    starting?.cancel()
    planning?.cancel()
    clock?.cancel()
    playing = nil
    planned = nil
    isRecorded = false
    wantsToPlay = true
    phase = .loading
    self.position = position
    length = track.length ?? 0
    savePlace()
    starting = Task {
      await engine.stop()
      do {
        let source = try await files.source(of: track)
        guard !Task.isCancelled else { return }
        let song = AudioEngine.Song(source)
        try await engine.load(song, at: position, playing: wantsToPlay)
        guard !Task.isCancelled else { return }
        playing = song.id
        began()
        await refresh()
      } catch {
        if !Task.isCancelled { fail(error) }
      }
    }
  }

  /// The engine has the current song, just now or by going on to it.
  private func began() {
    failures = 0
    problem = nil
    phase = wantsToPlay ? .playing : .paused
    // Pressed while it was loading.
    if !wantsToPlay { Task { await engine.pause() } }
    if wantsToPlay {
      record()
      watch()
    }
    plan()
  }

  /// A seek in a stream is a wait too short to be worth a sign.
  private func showWaiting(_ waits: Bool) {
    noticing?.cancel()
    guard waits else { return isWaiting = false }
    noticing = Task {
      try? await Task.sleep(for: .milliseconds(300))
      if !Task.isCancelled { isWaiting = true }
    }
  }

  private func record() {
    guard !isRecorded, let track = queue.current else { return }
    isRecorded = true
    library.change { $0.recordPlay(of: track) }
  }

  private func fail(_ error: any Error, staying: Bool = false) {
    let title = queue.current?.title ?? ""
    let reason = (error as? HelperError)?.text ?? (error as? SongFileError)?.text ?? (error as? StreamError)?.text
      ?? (error as? TelegramError)?.text ?? (error as? ServerError)?.text
    problem = reason.map { "\(title): \($0)" } ?? String(localized: "“\(title)” couldn’t be played.")
    playing = nil
    failures += 1
    // Three in a row mean it is not the songs.
    if wantsToPlay, !staying, failures < 3, queue.repeats != .one, let next = queue.nextIndex, next != queue.index {
      queue.select(next)
      let kept = problem
      start(at: 0)
      problem = kept
    } else {
      wantsToPlay = false
      phase = .paused
      clock?.cancel()
      savePlace()
    }
  }

  // MARK: What follows

  private func queueChanged() {
    savePlace()
    plan()
  }

  /// Hands the engine the next song, early enough to follow without a gap. A song that has to be fetched is fetched
  /// a minute ahead: sooner would often be for nothing, as people skip.
  private func plan() {
    planning?.cancel()
    guard let playing else { return }
    guard let index = queue.following else {
      planned = nil
      planning = Task { await engine.setNext(nil) }
      return
    }
    let track = queue.tracks[index]
    if planned?.track == track { return }
    planned = nil
    planning = Task {
      await engine.setNext(nil)
      if !files.isAtHand(track) {
        while !Task.isCancelled {
          let status = await engine.status
          let wait = status.length - status.position - 60
          if status.song != playing || wait <= 0 { break }
          try? await Task.sleep(for: .seconds(status.isPlaying ? max(1, wait) : 5))
        }
      }
      // If it cannot be had it is tried again when its turn comes, and only then reported.
      guard !Task.isCancelled, let source = try? await files.source(of: track), !Task.isCancelled else { return }
      let song = AudioEngine.Song(source)
      planned = (song.id, track)
      await engine.setNext(song)
    }
  }

  private func handle(_ event: AudioEngine.Event) {
    switch event {
    case .advanced(let id):
      guard phase != .loading, let index = queue.following else { return }
      queue.select(index)
      // It went on to what was to come next a moment before that changed.
      guard let planned, planned.id == id, planned.track == queue.current else { return start(at: 0) }
      self.planned = nil
      beginnings += 1
      playing = id
      isRecorded = false
      position = 0
      length = queue.current?.length ?? 0
      began()
      savePlace()
      Task { await refresh() }
    case .ended:
      guard phase == .playing else { return }
      if let index = queue.following {
        queue.select(index)
        start(at: 0)
      } else {
        wantsToPlay = false
        park()
      }
    case .failed(let id, let error):
      if planned?.id == id { planned = nil }
      guard playing == id else { return }
      // YouTube has made another file of it meanwhile: the same song, from there on.
      if error == .changed, restarted != queue.current {
        restarted = queue.current
        start(at: position)
      } else {
        // Without a connection the next song would not play either, and this one goes on from here later.
        fail(error ?? .notStreamable, staying: error == .lost)
      }
    case .waiting(let waits): showWaiting(waits)
    case .outputLost:
      wantsToPlay = false
      phase = .paused
      clock?.cancel()
      Task { await refresh() }
    case .noOutput:
      wantsToPlay = false
      phase = .paused
      clock?.cancel()
      problem = String(localized: "There is no sound output to play to.")
    }
  }

  // MARK: The place

  private func watch() {
    clock?.cancel()
    clock = Task { [weak self] in
      var ticks = 0
      while !Task.isCancelled {
        await self?.refresh()
        ticks += 1
        // So that a crash costs half a minute at most.
        if ticks.isMultiple(of: 30) { self?.savePlace() }
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  private func refresh() async {
    let status = await engine.status
    guard let playing, status.song == playing else { return }
    position = status.position
    length = status.length
    if arrived != status.arrived { arrived = status.arrived }
  }

  private func savePlace() {
    let queue = queue, position = position
    library.change {
      $0.queue.tracks = queue.tracks
      $0.queue.index = queue.index
      $0.queue.position = position
    }
  }

  /// For when the app quits.
  func close() async {
    await refresh()
    clock?.cancel()
    starting?.cancel()
    planning?.cancel()
    if queue.current != nil { savePlace() }
    saveSettings()
    await engine.stop()
  }
}
