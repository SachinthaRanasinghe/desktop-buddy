import AppKit
import SceneKit
import SwiftUI

/// Small still renders of each character, for the picker. Rendered offscreen once and cached.
@MainActor
enum CharacterThumbnails {
    private static var cache: [String: NSImage] = [:]
    private static let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)

    static func image(_ kind: CharacterKind, color: BimoColor, accessory: Accessory) -> NSImage {
        let key = "\(kind.rawValue)-\(color.rawValue)-\(accessory.rawValue)"
        if let cached = cache[key] { return cached }
        let rig = RobotRig(palette: kind.palette(for: color), kind: kind, accessory: accessory)
        rig.leftEye.geometry = rig.eyeGeometry(Expression.happy.leftEye)
        rig.rightEye.geometry = rig.eyeGeometry(Expression.happy.rightEye)
        rig.blush.opacity = 1
        let pointsPerUnit: CGFloat = 30
        let size = CGSize(width: 64, height: 64)
        rig.root.position = SCNVector3(size.width / pointsPerUnit / 2, 0.08, 0)
        rig.root.eulerAngles.y = -0.3
        rig.frameCamera(viewSize: size, pointsPerUnit: pointsPerUnit)
        renderer.scene = rig.scene
        renderer.pointOfView = rig.cameraNode
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: size.width * 2, height: size.height * 2),
                                      antialiasingMode: .multisampling4X)
        image.size = size
        cache[key] = image
        return image
    }
}

/// The grid of characters to choose from, in groups order (robot, animals, space, food, fantasy).
struct CharacterPicker: View {
    @Bindable var settings: SettingsStore

    private let columns = [GridItem(.adaptive(minimum: 74), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            ForEach(CharacterKind.allCases) { tile($0) }
        }
        .padding(.vertical, 4)
    }

    private func tile(_ kind: CharacterKind) -> some View {
        let selected = settings.character == kind
        return Button {
            if settings.character != kind {
                settings.character = kind
                // A new character starts in its own colours.
                settings.bimoColor = .natural
            }
        } label: {
            VStack(spacing: 2) {
                Image(nsImage: CharacterThumbnails.image(kind, color: selected ? settings.bimoColor : .natural,
                                                         accessory: settings.accessory))
                    .resizable()
                    .frame(width: 54, height: 54)
                Text(kind.name).font(.caption.weight(.semibold))
                Text(kind.kindTitle).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: 74, height: 92)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(kind.name) the \(kind.kindTitle.lowercased())")
        .accessibilityLabel("\(kind.name), \(kind.kindTitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
