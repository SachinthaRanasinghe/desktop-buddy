import AppKit

/// The buddies to choose from. All are original designs built from simple 3D shapes, and all
/// share one skeleton, so every animation and expression works for each of them.
enum CharacterKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case bimo, cat, bunny, fox, penguin, alien, astroBear, dumpling, boba, strawberry, dragon, ghost, slime

    var id: String { rawValue }

    /// The buddy's own name, used in the app and in what it says.
    var name: String {
        switch self {
        case .bimo: "Bimo"
        case .cat: "Miso"
        case .bunny: "Pip"
        case .fox: "Rusty"
        case .penguin: "Pebble"
        case .alien: "Zib"
        case .astroBear: "Cosmo"
        case .dumpling: "Bao"
        case .boba: "Tapi"
        case .strawberry: "Berry"
        case .dragon: "Puff"
        case .ghost: "Wisp"
        case .slime: "Jelly"
        }
    }

    /// What it is, shown under the name in Settings.
    var kindTitle: String {
        switch self {
        case .bimo: "Robot"
        case .cat: "Cat"
        case .bunny: "Bunny"
        case .fox: "Fox"
        case .penguin: "Penguin"
        case .alien: "Alien"
        case .astroBear: "Astro bear"
        case .dumpling: "Dumpling"
        case .boba: "Boba tea"
        case .strawberry: "Strawberry"
        case .dragon: "Dragon"
        case .ghost: "Ghost"
        case .slime: "Slime"
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case robots = "Robot", animals = "Animals", space = "Space friends", food = "Food buddies",
             fantasy = "Fantasy"
        var id: String { rawValue }
    }

    var group: Group {
        switch self {
        case .bimo: .robots
        case .cat, .bunny, .fox, .penguin: .animals
        case .alien, .astroBear: .space
        case .dumpling, .boba, .strawberry: .food
        case .dragon, .ghost, .slime: .fantasy
        }
    }

    /// Characters that float instead of walking on legs.
    var floats: Bool { self == .ghost || self == .slime }
    /// Characters with glowing screen eyes rather than ink-dot eyes.
    var hasScreenFace: Bool { self == .bimo }

    /// The character's own colours.
    var naturalPalette: BimoPalette {
        func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(calibratedRed: r, green: g, blue: b, alpha: 1)
        }
        let ink = c(0.1, 0.08, 0.12)
        let pink = c(1.0, 0.55, 0.68)
        switch self {
        case .bimo: return BimoPalette.palette(for: .lilac)
        case .cat: return BimoPalette(shell: c(1.0, 0.72, 0.42), accent: pink, eyes: ink, belly: c(1, 0.96, 0.9))
        case .bunny: return BimoPalette(shell: c(0.97, 0.95, 0.97), accent: pink, eyes: ink, belly: c(1, 0.9, 0.93))
        case .fox: return BimoPalette(shell: c(1.0, 0.52, 0.18), accent: c(0.32, 0.2, 0.14), eyes: ink,
                                      belly: c(1, 0.97, 0.93))
        case .penguin: return BimoPalette(shell: c(0.2, 0.25, 0.4), accent: c(1.0, 0.62, 0.18), eyes: ink,
                                          belly: c(0.98, 0.98, 1))
        case .alien: return BimoPalette(shell: c(0.52, 0.92, 0.45), accent: c(0.72, 0.45, 1.0), eyes: ink,
                                        belly: c(0.78, 1, 0.72))
        case .astroBear: return BimoPalette(shell: c(0.66, 0.45, 0.3), accent: c(0.95, 0.8, 0.6), eyes: ink,
                                            belly: c(0.95, 0.8, 0.6))
        case .dumpling: return BimoPalette(shell: c(0.99, 0.95, 0.86), accent: c(1.0, 0.6, 0.6), eyes: ink,
                                           belly: c(1, 0.98, 0.93))
        case .boba: return BimoPalette(shell: c(0.88, 0.7, 0.52), accent: c(1.0, 0.5, 0.65), eyes: ink,
                                       belly: c(0.3, 0.18, 0.14))
        case .strawberry: return BimoPalette(shell: c(0.96, 0.24, 0.32), accent: c(0.36, 0.8, 0.36), eyes: ink,
                                             belly: c(1, 0.9, 0.45))
        case .dragon: return BimoPalette(shell: c(0.45, 0.86, 0.72), accent: c(1.0, 0.8, 0.36), eyes: ink,
                                         belly: c(1, 0.93, 0.7))
        case .ghost: return BimoPalette(shell: c(0.96, 0.97, 1.0), accent: c(0.7, 0.62, 1.0), eyes: ink,
                                        belly: c(0.96, 0.97, 1))
        case .slime: return BimoPalette(shell: c(0.42, 0.78, 1.0), accent: c(0.65, 0.9, 1.0), eyes: ink,
                                        belly: c(0.8, 0.95, 1))
        }
    }

    /// Colours for a choice in the colour picker: "Natural" keeps the character's own colours,
    /// any other choice repaints its main colour.
    func palette(for color: BimoColor) -> BimoPalette {
        if self == .bimo { return BimoPalette.palette(for: color == .natural ? .lilac : color) }
        var palette = naturalPalette
        if color != .natural { palette.shell = BimoPalette.palette(for: color).shell }
        return palette
    }
}

/// Something to wear. Every character can wear any of them.
enum Accessory: String, CaseIterable, Codable, Identifiable, Sendable {
    case none, bow, cap, flower, glasses, headphones, crown, bowTie

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "Nothing"
        case .bow: "Bow"
        case .cap: "Cap"
        case .flower: "Flower"
        case .glasses: "Glasses"
        case .headphones: "Headphones"
        case .crown: "Crown"
        case .bowTie: "Bow tie"
        }
    }

    var symbol: String {
        switch self {
        case .none: "circle.slash"
        case .bow: "gift"
        case .cap: "graduationcap"
        case .flower: "camera.macro"
        case .glasses: "eyeglasses"
        case .headphones: "headphones"
        case .crown: "crown"
        case .bowTie: "necktie"
        }
    }
}
