import GameController
import UIKit

/// macOS focuses text fields as they appear. Without a hardware keyboard that would
/// raise the on-screen one over half the window, so only a tap does it. Phones always wait for one.
enum PadHardwareKeyboard {
    static var focusesFields: Bool { UIDevice.current.userInterfaceIdiom == .pad && GCKeyboard.coalesced != nil }
}
