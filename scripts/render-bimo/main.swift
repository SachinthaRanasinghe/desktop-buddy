// Makes the pictures of Bimo for the iPhone app from the Mac's 3D character. Run scripts/render-bimo.sh.
import AppKit
import SceneKit

struct Pose {
    var name: String
    var face = Expression.neutral
    /// Arm angles; nil hangs down.
    var left: CGFloat?, right: CGFloat?
    var look = CGPoint.zero
    /// Tilt of the body: forward and sideways.
    var tilt = CGPoint.zero
    var accessory = Accessory.none
    var blinks = false
    /// Only the head, for small places.
    var isHead = false
}

func picture(_ pose: Pose) -> Data? {
    let rig = RobotRig(accessory: pose.accessory)
    let s = RobotRig.eyeScale, open: CGFloat = pose.blinks ? 0.08 : 1
    rig.leftEye.geometry = rig.eyeGeometry(pose.face.leftEye)
    rig.rightEye.geometry = rig.eyeGeometry(pose.face.rightEye)
    rig.leftEye.scale = SCNVector3(s, s * pose.face.leftScale * open, 1)
    rig.rightEye.scale = SCNVector3(-s, s * pose.face.rightScale * open, 1)
    rig.blush.opacity = pose.face.showsBlush ? 1 : 0
    rig.eyesLook.position = SCNVector3(pose.look.x * 0.07, 0.1 + pose.look.y * 0.05, 0.66)
    rig.headLook.eulerAngles = SCNVector3(-pose.look.y * 0.2, pose.look.x * 0.35, 0)
    rig.headPivot.eulerAngles = SCNVector3(pose.tilt.x, 0, pose.tilt.y)
    if let left = pose.left { rig.leftArm.eulerAngles.z = left }
    if let right = pose.right { rig.rightArm.eulerAngles.z = right }
    if pose.isHead { for part in [rig.leftLeg, rig.rightLeg, rig.leftArm, rig.rightArm] { part.isHidden = true } }
    // The view, in scene units: how much is shown, and where its middle is.
    let side: CGFloat = pose.isHead ? 1.66 : 2
    rig.cameraNode.camera?.orthographicScale = Double(side / 2)
    rig.cameraNode.position = SCNVector3(0, pose.isHead ? 0.93 : 0.92, 10)

    let renderer = SCNRenderer(device: nil)
    renderer.scene = rig.scene
    renderer.pointOfView = rig.cameraNode
    let pixels = pose.isHead ? 240 : 720
    // Drawn larger and made smaller, for smooth edges.
    let image = renderer.snapshot(atTime: 0, with: CGSize(width: pixels * 3, height: pixels * 3), antialiasingMode: .multisampling4X)
    guard let large = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let small = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    small.interpolationQuality = .high
    small.draw(large, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return small.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
}

let poses: [Pose] = [
    Pose(name: "hello", face: .happy, right: -0.75),
    Pose(name: "hello-2", face: .happy, right: -0.3),
    Pose(name: "ready"),
    Pose(name: "ready-blink", blinks: true),
    Pose(name: "working", look: CGPoint(x: -0.45, y: -0.3), accessory: .headphones),
    Pose(name: "working-blink", look: CGPoint(x: -0.45, y: -0.3), accessory: .headphones, blinks: true),
    Pose(name: "asking", face: .surprised, right: -0.45, look: CGPoint(x: -0.3, y: 0.1), tilt: CGPoint(x: 0, y: 0.12)),
    Pose(name: "asking-blink", face: .surprised, right: -0.45, look: CGPoint(x: -0.3, y: 0.1), tilt: CGPoint(x: 0, y: 0.12), blinks: true),
    Pose(name: "done", face: .happy, left: 0.55, right: -0.55),
    Pose(name: "sleeping", face: .sleeping, tilt: CGPoint(x: 0.2, y: 0.14)),
    Pose(name: "head-ready", isHead: true),
    Pose(name: "head-working", look: CGPoint(x: -0.45, y: -0.3), accessory: .headphones, isHead: true),
    Pose(name: "head-asking", face: .surprised, isHead: true),
    Pose(name: "head-done", face: .happy, isHead: true),
    Pose(name: "head-sleeping", face: .sleeping, isHead: true),
]

let catalog = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Bimo", isDirectory: true)
for pose in poses {
    let set = catalog.appendingPathComponent("bimo-\(pose.name).imageset", isDirectory: true)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    guard let png = picture(pose) else { print("No picture of \(pose.name)"); exit(1) }
    try png.write(to: set.appendingPathComponent("\(pose.name).png"))
    try Data(#"{"images":[{"filename":"\#(pose.name).png","idiom":"universal"}],"info":{"author":"xcode","version":1}}"#.utf8).write(to: set.appendingPathComponent("Contents.json"))
}
try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8).write(to: catalog.appendingPathComponent("Contents.json"))
print("\(poses.count) pictures made")
