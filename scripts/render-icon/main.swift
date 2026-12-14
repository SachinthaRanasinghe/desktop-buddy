// Renders the app icon from the real Bimo model: Bimo standing on a little menu bar.
// Usage: scripts/make-icon.sh  (compiles this with the robot sources)
import AppKit
import SceneKit

@MainActor func renderIcon(to path: String) {
    let rig = RobotRig()
    rig.leftEye.geometry = rig.eyeGeometry(.happy)
    rig.rightEye.geometry = rig.eyeGeometry(.happy)
    rig.blush.opacity = 1
    rig.headLook.eulerAngles.y = -0.15

    // Feet 190 px above the bottom of an 824 px view, at 330 px per scene unit.
    let view = CGSize(width: 824, height: 824)
    let pointsPerUnit: CGFloat = 330
    rig.root.position = SCNVector3(412 / pointsPerUnit, 190 / pointsPerUnit, 0)
    rig.frameCamera(viewSize: view, pointsPerUnit: pointsPerUnit)
    let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    renderer.scene = rig.scene
    renderer.pointOfView = rig.cameraNode
    let bimo = renderer.snapshot(atTime: 0, with: view, antialiasingMode: .multisampling4X)

    let icon = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
        let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
        let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.current?.restoreGraphicsState()

        shape.addClip()
        NSGradient(colors: [
            NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.22, alpha: 1),
            NSColor(calibratedRed: 0.22, green: 0.20, blue: 0.48, alpha: 1),
            NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.75, alpha: 1),
        ])!.draw(in: tile, angle: 80)
        // The menu bar Bimo walks on.
        let bar = NSBezierPath(roundedRect: NSRect(x: 100, y: 100 + 190 - 44, width: 824, height: 44),
                               xRadius: 0, yRadius: 0)
        NSColor(calibratedWhite: 1, alpha: 0.8).setFill()
        bar.fill()
        bimo.draw(in: tile)
        return true
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    icon.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

MainActor.assumeIsolated { renderIcon(to: CommandLine.arguments[1]) }
