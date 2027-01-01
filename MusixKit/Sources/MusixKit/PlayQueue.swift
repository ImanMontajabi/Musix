/// The songs to play, which one is playing, and what comes after it.
public struct PlayQueue: Sendable, Equatable {
  public enum Repeats: String, Codable, Sendable, CaseIterable { case off, all, one }

  public private(set) var tracks: [Track] = []
  /// Positions in `tracks` in the order they are played. Shuffling changes this and never the list itself, so turning
  /// it off goes on in the list's own order, and going back finds the song that was really played before.
  private var order: [Int] = []
  /// Where in `order` the current song is. Nil only when there are no songs.
  private var cursor: Int?

  public var repeats = Repeats.off
  public private(set) var isShuffled = false

  public init() {}

  public var index: Int? { cursor.map { order[$0] } }
  public var current: Track? { index.map { tracks[$0] } }

  /// The song that follows when this one is over.
  public var following: Int? { repeats == .one ? index : nextIndex }
  /// The song that the Next button goes to.
  public var nextIndex: Int? {
    guard let cursor else { return nil }
    if cursor + 1 < order.count { return order[cursor + 1] }
    return repeats == .all ? order.first : nil
  }
  public var previousIndex: Int? {
    guard let cursor else { return nil }
    if cursor > 0 { return order[cursor - 1] }
    return repeats == .all ? order.last : nil
  }

  public mutating func replace(with tracks: [Track], at index: Int) {
    self.tracks = tracks
    order = Array(tracks.indices)
    cursor = tracks.isEmpty ? nil : min(max(0, index), tracks.count - 1)
    if isShuffled { shuffle() }
  }

  /// Makes the song at `index` the current one.
  public mutating func select(_ index: Int) {
    if let place = order.firstIndex(of: index) { cursor = place }
  }

  public mutating func setShuffled(_ shuffled: Bool) {
    guard shuffled != isShuffled else { return }
    isShuffled = shuffled
    if shuffled {
      shuffle()
    } else if let index {
      order = Array(tracks.indices)
      cursor = index
    }
  }

  /// Puts `new` right behind the current song, in both orders.
  public mutating func insertNext(_ new: [Track]) { insert(new, at: index.map { $0 + 1 } ?? 0, order: cursor.map { $0 + 1 } ?? 0) }

  public mutating func append(_ new: [Track]) { insert(new, at: tracks.count, order: order.count) }

  /// For what is learned about a song while it waits. Which song it is must not change.
  public mutating func update(_ body: (inout Track) -> Void) {
    for index in tracks.indices { body(&tracks[index]) }
  }

  /// When the current song goes, the one behind it becomes current.
  public mutating func remove(at index: Int) {
    guard tracks.indices.contains(index), let place = order.firstIndex(of: index), let cursor else { return }
    tracks.remove(at: index)
    order.remove(at: place)
    for other in order.indices where order[other] > index { order[other] -= 1 }
    self.cursor = tracks.isEmpty ? nil : min(place < cursor ? cursor - 1 : cursor, order.count - 1)
  }

  private mutating func insert(_ new: [Track], at index: Int, order place: Int) {
    guard !new.isEmpty else { return }
    tracks.insert(contentsOf: new, at: index)
    for other in order.indices where order[other] >= index { order[other] += new.count }
    order.insert(contentsOf: index..<(index + new.count), at: place)
    if cursor == nil { cursor = 0 }
  }

  /// The current song first, then every other one once.
  private mutating func shuffle() {
    guard let index else { return }
    order = [index] + tracks.indices.filter { $0 != index }.shuffled()
    cursor = 0
  }
}
