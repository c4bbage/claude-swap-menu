import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    @MainActor
    private(set) var coordinator: AppCoordinator?

    func setCoordinator(_ coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }
}
