import SwiftUI

@main
struct AYIMEApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(model)
                .task { await model.onLaunch() }
                .onOpenURL { model.handleOpenURL($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.onBecameActive()
            case .background: AppModel.scheduleHotwordRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(AppModel.hotwordsTaskID)) {
            AppModel.scheduleHotwordRefresh()
            await AppModel.backgroundRefresh()
        }
    }
}
