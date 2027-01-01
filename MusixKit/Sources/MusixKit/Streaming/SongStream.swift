import Foundation

/// A song that can be played while it comes down.
///
/// Whoever plays it or is about to keeps it. When nobody does, the download stops and what there is of it goes.
public final class SongStream: Sendable {
  /// In seconds, and known before the sound is there.
  public let length: Double
  private let file: PartialFile
  private let fragments: FragmentedMP4?
  private let task: Task<Void, Never>
  private let folder: URL
  private let lease: (any AnyObject & Sendable)?

  private init(
    length: Double, file: PartialFile, fragments: FragmentedMP4?, task: Task<Void, Never>, folder: URL,
    lease: (any AnyObject & Sendable)?
  ) {
    self.lease = lease
    self.length = length
    self.file = file
    self.fragments = fragments
    self.task = task
    self.folder = folder
  }

  deinit {
    task.cancel()
    try? FileManager.default.removeItem(at: folder)
  }

  /// Returns as soon as enough is there to know what it is and how long.
  ///
  /// `folder` is the stream's own. `length` is what the source says, for a format that does not know itself before its
  /// end. `whenWhole` may move the file away. `lease` is let go of together with the stream.
  static func open(
    in folder: URL, session: URLSession, length: Double? = nil, pauses: [Double] = SongDownload.pauses,
    address: @escaping SongDownload.Address, whenWhole: @escaping @Sendable (URL) async -> Void = { _ in },
    lease: (any AnyObject & Sendable)? = nil
  ) async throws -> SongStream {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    do {
      let file = try PartialFile(folder.appending(path: "song"))
      // A page that says what is wrong can come down whole too. Only what can be played is a song.
      let (isSong, found) = AsyncStream<Void>.makeStream()
      let task = Task {
        await SongDownload(file: file, session: session, address: address, pauses: pauses).run()
        if file.isWhole { for await _ in isSong { await whenWhole(file.url) } }
      }
      do {
        let (exact, fragments) = try await look(at: file)
        found.yield()
        found.finish()
        return SongStream(
          length: exact ?? length ?? 0, file: file, fragments: fragments, task: task, folder: folder,
          lease: lease)
      } catch {
        task.cancel()
        throw error
      }
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }

  /// On a thread that may wait. The length is nil when the file can only guess.
  private static func look(at file: PartialFile) async throws -> (Double?, FragmentedMP4?) {
    let reading = Reading(file)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        Thread.detachNewThread {
          continuation.resume(
            with: Result {
              if let fragments = try FragmentedMP4(reading) {
                return (Double(fragments.frames) / fragments.decoded.sampleRate, fragments)
              }
              let samples = try StreamSamples(reading)
              return (samples.isEstimated ? nil : Double(samples.frames) / samples.format.sampleRate, nil)
            })
        }
      }
    } onCancel: {
      reading.cancel()
    }
  }

  /// Why no more of it comes, if that is so.
  var error: (any Error)? { file.error }
  /// How much of it is there, from 0 to 1.
  public var portion: Double { file.size.map { Double(file.count) / Double(max(1, $0)) } ?? 0 }

  func reading() -> Reading { Reading(file) }
  func samples(_ reading: Reading) throws -> any Samples {
    try fragments.map { try FragmentSamples($0, reading) } ?? StreamSamples(reading)
  }
}
