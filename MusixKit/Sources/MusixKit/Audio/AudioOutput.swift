import CoreAudio
import Foundation
import IOKit.audio

/// What the Mac plays to.
struct AudioOutput: Equatable, Sendable {
  let id: AudioDeviceID
  let name: String
  /// Which connector of the device is in use, for one that is both speaker and headphone jack.
  let port: UInt32

  static var current: AudioOutput? {
    guard let id: AudioDeviceID = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
      id != kAudioObjectUnknown
    else { return nil }
    return AudioOutput(id: id, name: name(of: id), port: port(of: id))
  }

  /// False once it has been unplugged, switched off or taken out of reach.
  var isPresent: Bool {
    guard let isAlive: UInt32 = Self.read(id, kAudioDevicePropertyDeviceIsAlive), isAlive != 0 else { return false }
    return !isHeadphoneJack(port) || isHeadphoneJack(Self.port(of: id))
  }

  /// Plugging headphones in changes the connector too, and is no loss.
  private func isHeadphoneJack(_ port: UInt32) -> Bool { port == kIOAudioOutputPortSubTypeHeadphones }

  private static func port(of id: AudioDeviceID) -> UInt32 {
    read(id, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput) ?? 0
  }

  private static func name(of id: AudioDeviceID) -> String {
    var address = self.address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr else { return "" }
    return name?.takeRetainedValue() as String? ?? ""
  }

  /// Calls `changed` whenever the device turns to another connector, until what it returns is let go.
  func watchPort(_ changed: @escaping @Sendable () -> Void) -> AnyObject { PortWatcher(id, changed) }

  private final class PortWatcher: Sendable {
    private let id: AudioDeviceID
    private let block: @Sendable (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    init(_ id: AudioDeviceID, _ changed: @escaping @Sendable () -> Void) {
      self.id = id
      block = { _, _ in changed() }
      var address = AudioOutput.address(kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput)
      AudioObjectAddPropertyListenerBlock(id, &address, .global(), block)
    }

    deinit {
      var address = AudioOutput.address(kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput)
      AudioObjectRemovePropertyListenerBlock(id, &address, .global(), block)
    }
  }

  private static func read<Value: BitwiseCopyable>(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> Value? {
    var address = self.address(selector, scope)
    var size = UInt32(MemoryLayout<Value>.size)
    return withUnsafeTemporaryAllocation(of: Value.self, capacity: 1) { value in
      AudioObjectGetPropertyData(object, &address, 0, nil, &size, value.baseAddress!) == noErr ? value[0] : nil
    }
  }

  private static func address(
    _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }
}
