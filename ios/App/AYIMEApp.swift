import SwiftUI

@main
struct AYIMEApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder private var page: some View {
        #if DEBUG
        if KeyboardTestView.isOn {
            KeyboardTestView()
        } else if DarkField.isOn {
            VStack {
                DarkField().frame(height: 44).padding()
                Spacer()
            }
        } else {
            HomeView().preferredColorScheme(Self.testedLook)
        }
        #else
        HomeView()
        #endif
    }

    #if DEBUG
    /// For testBack: an app that is dark by itself.
    private static let testedLook: ColorScheme? = ProcessInfo.processInfo.arguments.contains("-lookDark") ? .dark : nil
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
        .backgroundTask(.processing(AppModel.wordsTaskID)) {
            AppModel.scheduleHotwordRefresh()
            await AppModel.backgroundRefresh()
        }
    }
}

#if DEBUG
/// For testBack: a field that wants a dark keyboard, as some apps have them.
private struct DarkField: UIViewRepresentable {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-fieldDark") }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.borderStyle = .roundedRect
        field.keyboardAppearance = .dark
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {}
}
#endif
