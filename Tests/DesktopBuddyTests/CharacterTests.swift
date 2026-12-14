import SceneKit
import Testing
@testable import Desktop_Buddy

@MainActor
@Suite struct CharacterTests {
    @Test func everyCharacterHasItsOwnName() {
        let names = CharacterKind.allCases.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(CharacterKind.bimo.name == "Bimo")
    }

    @Test func everyGroupHasCharacters() {
        for group in CharacterKind.Group.allCases {
            #expect(CharacterKind.allCases.contains { $0.group == group }, "\(group) is empty")
        }
    }

    @Test func naturalColorKeepsTheCharactersOwnColors() {
        let fox = CharacterKind.fox
        #expect(fox.palette(for: .natural).shell == fox.naturalPalette.shell)
        #expect(fox.palette(for: .sky).shell == BimoPalette.palette(for: .sky).shell)
        // Repainting keeps the details (belly, accent) in the character's own colours.
        #expect(fox.palette(for: .sky).belly == fox.naturalPalette.belly)
    }

    /// Every character, in every accessory, fits in the window: nothing pokes above the top.
    @Test func everyLookFitsUnderTheTopOfTheScreen() {
        for kind in CharacterKind.allCases {
            for accessory in Accessory.allCases {
                let rig = RobotRig(palette: kind.naturalPalette, kind: kind, accessory: accessory)
                let top = highestPoint(of: rig.root, in: rig.root)
                #expect(top <= RobotRig.height + 0.06, "\(kind) with \(accessory) reaches \(top)")
            }
        }
    }

    @Test func changingCharacterReplacesTheBody() {
        let rig = RobotRig()
        let before = rig.costume
        rig.dress(.cat, accessory: .crown, palette: CharacterKind.cat.naturalPalette)
        #expect(rig.kind == .cat)
        #expect(before.parent == nil)
        #expect(rig.costume.parent === rig.headLook)
        // Old arm parts are gone: one limb and one hand per arm.
        #expect(rig.leftArm.childNodes.filter { $0.name == "costume" }.count == 2)
        rig.dress(.slime, accessory: .none, palette: CharacterKind.slime.naturalPalette)
        #expect(rig.leftLeg.isHidden)
    }

    private func highestPoint(of node: SCNNode, in space: SCNNode) -> CGFloat {
        var top = -CGFloat.infinity
        node.enumerateHierarchy { child, _ in
            guard child.geometry != nil, !child.isHidden else { return }
            let (lo, hi) = child.boundingBox
            for x in [lo.x, hi.x] { for y in [lo.y, hi.y] { for z in [lo.z, hi.z] {
                top = max(top, child.convertPosition(SCNVector3(x, y, z), to: space).y)
            } } }
        }
        return top
    }
}
