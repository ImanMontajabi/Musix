// Prints the current keyboard input source's ID, for scripts/test-ui.sh: XCUITest types through the current layout,
// so a non-Latin one turns text into other letters. Read-only on purpose: the layout is the user's to change.
import Carbon

let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
guard let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
    fatalError("the current input source has no ID")
}
print(Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String)
