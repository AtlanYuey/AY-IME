import SwiftUI

@main
struct AYIMEApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder private var page: some View {
        #if DEBUG
        if KeyboardTestView.isOn { KeyboardTestView() } else { HomeView().preferredColorScheme(Self.testedLook) }
        #else
        HomeView()
        #endif
    }

    #if DEBUG
    /// For testBack: an app that is dark by itself, or a field that wants a dark keyboard.
    private static let testedLook: ColorScheme? = {
        let wanted = ProcessInfo.processInfo.arguments
        if wanted.contains("-fieldDark") {
            for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                    nonisolated(unsafe) let object = note.object
                    MainActor.assumeIsolated {
                        if let field = object as? UITextField, field.keyboardAppearance != .dark {
                            field.keyboardAppearance = .dark
                            field.reloadInputViews()
                        } else if let field = object as? UITextView, field.keyboardAppearance != .dark {
                            field.keyboardAppearance = .dark
                            field.reloadInputViews()
                        }
                    }
                }
            }
        }
        return wanted.contains("-lookDark") ? .dark : nil
    }()
    #endif

    var body: some Scene {
        WindowGroup {
            page
                .environment(model)
                .task { await model.onLaunch() }
                .onOpenURL { model.handleOpenURL($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.onBecameActive()
            case .background:
                model.onResignedActive()
                AppModel.scheduleHotwordRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(AppModel.hotwordsTaskID)) {
            AppModel.scheduleHotwordRefresh()
            await AppModel.backgroundRefresh()
        }
    }
}
