import Foundation

/// 从其他 App 粘贴: whether iOS asks each time the keyboard looks at the clipboard. Only the user can
/// change that, in Settings; here is the way there.
enum PasteAccess {
    /// `ayime://paste`. The keyboard cannot open Settings by itself, the app does it.
    static let page = "paste"

    /// The user has been there. Until then the clipboard of the keyboard offers the way first of all.
    static var visited: Bool {
        get { defaults?.bool(forKey: "pasteAccessVisited") ?? false }
        set { defaults?.set(newValue, forKey: "pasteAccessVisited") }
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppGroup.identifier) }
}
