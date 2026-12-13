import AppKit

/// Short, soft system sounds for reactions. No bundled audio files needed.
enum BuddySound: String, CaseIterable {
    case poke = "Pop"
    case taskDone = "Glass"
    case focusDone = "Hero"
    case focusStart = "Tink"
    case breakStart = "Bottle"
    case breakOver = "Ping"
    case hello = "Purr"
}

final class SoundPlayer {
    var enabled = true
    var volume: Float = 0.5
    var isMuted: () -> Bool = { false }
    private var cache: [BuddySound: NSSound] = [:]

    func play(_ sound: BuddySound, force: Bool = false) {
        guard force || (enabled && !isMuted()) else { return }
        let player = cache[sound] ?? NSSound(named: NSSound.Name(sound.rawValue))
        guard let player else { return }
        cache[sound] = player
        player.stop()
        player.volume = volume
        player.play()
    }
}
