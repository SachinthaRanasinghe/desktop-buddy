import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var buddy: BuddyWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = BuddyWindowController(scale: 1)
        controller.onPoke = { [weak controller] in
            controller?.animator.poke()
            controller?.bubble.say("Hehe, that tickles!")
        }
        controller.show(at: .bottomRight)
        buddy = controller
    }
}
