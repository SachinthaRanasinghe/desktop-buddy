// Renders the app icon from the real robot model.
// Usage: scripts/make-icon.sh  (compiles this with the robot sources)
import AppKit
import SceneKit

@MainActor func renderIcon(to path: String) {
    let size = 1024.0
    let rig = RobotRig()
    rig.leftEye.geometry = rig.eyeGeometry(.happy)
    rig.rightEye.geometry = rig.eyeGeometry(.happy)
    rig.blush.opacity = 1
    rig.root.eulerAngles.y = -0.12
    rig.cameraNode.camera?.fieldOfView = 26
    rig.cameraNode.position = SCNVector3(0, 1.75, 7.6)
    rig.cameraNode.look(at: SCNVector3(0, 1.55, 0))

    let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    renderer.scene = rig.scene
    renderer.pointOfView = rig.cameraNode
    let robot = renderer.snapshot(atTime: 0, with: CGSize(width: 820, height: 820), antialiasingMode: .multisampling4X)

    let icon = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        // macOS icon grid: ~824pt tile centred in 1024 canvas.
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
            NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.22, alpha: 1),
            NSColor(calibratedRed: 0.20, green: 0.22, blue: 0.52, alpha: 1),
            NSColor(calibratedRed: 0.45, green: 0.32, blue: 0.85, alpha: 1),
        ])!.draw(in: tile, angle: 70)
        // Soft cyan glow behind the robot.
        NSGradient(starting: NSColor(calibratedRed: 0.35, green: 0.85, blue: 1, alpha: 0.45),
                   ending: NSColor(calibratedRed: 0.35, green: 0.85, blue: 1, alpha: 0))!
            .draw(fromCenter: NSPoint(x: 512, y: 560), radius: 0, toCenter: NSPoint(x: 512, y: 560), radius: 380,
                  options: [])
        robot.draw(in: NSRect(x: 102, y: 70, width: 820, height: 820))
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
