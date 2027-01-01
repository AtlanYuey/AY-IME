import Foundation

/// 从其他 App 粘贴: whether iOS asks each time the keyboard looks at the clipboard. Only the user can
/// change that, in Settings; here is the way there.
enum PasteAccess {
    /// `ayime://paste`. The keyboard cannot open Settings by itself, the app does it.
    static let page = "paste"
}
