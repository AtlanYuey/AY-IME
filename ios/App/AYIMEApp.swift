import SwiftUI

@main
struct AYIMEApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder private var page: some View {
        #if DEBUG
        if KeyboardTestView.isOn { KeyboardTestView() } else { HomeView() }
        #else
        HomeView()
        #endif
    }

    #if DEBUG
    init() { KeyboardTestView.attachHardwareKeyboard() }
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
