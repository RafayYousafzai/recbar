import AppKit
import RecBarCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var app: RecBarApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if MoveToApplications.offerIfNeeded() { return }
        app = RecBarApplication()
    }

    func applicationWillTerminate(_ notification: Notification) {
        app?.shutdown()
    }
}

@main
enum RecBarMain {
    @MainActor
    private static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.run()
    }
}
