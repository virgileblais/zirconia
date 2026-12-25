import SwiftUI
import UIKit

/// Deliver a Home Screen action to the scene chosen by iOS. On a cold
/// start, the scene arrives before the workspace or notebook is available.
enum HomeAction: String {
    case newNote = "com.virgileblais.Zirconia.ios.newNote"
    case quickOpen = "com.virgileblais.Zirconia.ios.quickOpen"
}

@MainActor final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = session.configuration
        configuration.delegateClass = NotebookScene.self
        return configuration
    }
}

@MainActor final class NotebookScene: NSObject, UIWindowSceneDelegate {
    private static var queued = [String: HomeAction]()
    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let item = connectionOptions.shortcutItem, let action = HomeAction(rawValue: item.type) {
            Self.queued[session.persistentIdentifier] = action
        }
    }
    func sceneDidDisconnect(_ scene: UIScene) {
        Self.queued.removeValue(forKey: scene.session.persistentIdentifier)
    }
    static func attach(_ space: Workspace, window: UIWindow) {
        guard let id = window.windowScene?.session.persistentIdentifier, let action = queued.removeValue(forKey: id)
        else { return }
        Task { space.homeAction = action }
    }
    func windowScene(
        _ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let action = HomeAction(rawValue: item.type),
            let space = scene.windows.compactMap({ CommandView.windows.object(forKey: $0)?.workspace }).first,
            space.canPerformHomeAction
        else {
            completionHandler(false)
            return
        }
        space.homeAction = action
        completionHandler(true)
    }
}

extension Workspace {
    var canPerformHomeAction: Bool {
        panel == nil && !importing && !files.naming && files.pendingTrash == nil && active?.conflict != true
    }

    func performHomeAction() {
        guard !booting, let action = homeAction else { return }
        homeAction = nil
        guard canPerformHomeAction else { return }
        files.clear()
        searchPresented = false
        guard book?.vault != nil else {
            choose(folder: true)
            return
        }
        switch action {
        case .newNote: Task { await createNote() }
        case .quickOpen: panel = .search
        }
    }
}
