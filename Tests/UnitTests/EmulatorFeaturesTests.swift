import CoreGraphics
import Foundation
import XCTest
@testable import GalNexus

final class EmulatorFeaturesTests: XCTestCase {
    func testEmulatorControlProfileCodableAndLegacyMigration() throws {
        // Legacy GestureConfig JSON without emulatorProfile must decode cleanly
        let legacyJSON = """
        {
          "singleFingerTap": "confirm",
          "twoFingerTap": "cancelMenu",
          "twoFingerSwipeDown": "backlog",
          "longPress": "skipHold",
          "threeFingerTap": "hideUIToggle",
          "longPressDurationSec": 0.5,
          "showVirtualPad": true,
          "respectSafeArea": false,
          "orientationLock": "landscape"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(GestureConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.showVirtualPad)
        XCTAssertEqual(decodedLegacy.orientationLock, .landscape)
        XCTAssertEqual(decodedLegacy.emulatorProfile.directionalMode, .analogJoystick)
        XCTAssertEqual(decodedLegacy.emulatorProfile.emulationSpeed, .x1)

        // Full round-trip with custom mappings, turbo, filter, aspect ratio, speed, and offset
        var custom = EmulatorControlProfile.preset(.actionArcade)
        custom.keyMappings[.btnB] = .actionQuickSave
        custom.turboButtons = [.btnA, .btnY]
        custom.turboRateHz = 16.0
        custom.aspectRatioMode = .fourByThree
        custom.visualFilterMode = .crtScanlines
        custom.emulationSpeed = .x2
        custom.leftClusterOffset = CGPointCodable(x: 24, y: -36)
        custom.showFPSOverlay = true

        let config = GestureConfig(showVirtualPad: true, emulatorProfile: custom)
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(GestureConfig.self, from: encoded)
        XCTAssertEqual(decoded.emulatorProfile, custom)
        XCTAssertEqual(decoded.emulatorProfile.binding(for: .btnB), .actionQuickSave)
        XCTAssertTrue(decoded.emulatorProfile.turboButtons.contains(.btnY))
    }

    func testAnalogStickEightWayMappingAndDeadzone() {
        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.0, dy: 0.0, deadzone: 0.22), [])
        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.15, dy: -0.10, deadzone: 0.22), [])

        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.0, dy: -0.9, deadzone: 0.22), [.up])
        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.0, dy: 0.9, deadzone: 0.22), [.down])
        XCTAssertEqual(AnalogStickMapper.directions(dx: -0.9, dy: 0.0, deadzone: 0.22), [.left])
        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.9, dy: 0.0, deadzone: 0.22), [.right])

        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.7, dy: -0.7, deadzone: 0.22), [.up, .right])
        XCTAssertEqual(AnalogStickMapper.directions(dx: -0.7, dy: -0.7, deadzone: 0.22), [.up, .left])
        XCTAssertEqual(AnalogStickMapper.directions(dx: 0.7, dy: 0.7, deadzone: 0.22), [.down, .right])
        XCTAssertEqual(AnalogStickMapper.directions(dx: -0.7, dy: 0.7, deadzone: 0.22), [.down, .left])
    }

    func testKeyBindingSDLKeyCodeAndPresets() {
        XCTAssertEqual(EmulatorKeyBinding.enter.virtualKeySpec?.sdlKeyCode, 13)
        XCTAssertEqual(EmulatorKeyBinding.escape.virtualKeySpec?.sdlKeyCode, 27)
        XCTAssertEqual(EmulatorKeyBinding.arrowUp.virtualKeySpec?.sdlKeyCode, 0x40000052)
        XCTAssertEqual(EmulatorKeyBinding.shift.virtualKeySpec?.sdlKeyCode, 0x400000E1)
        XCTAssertEqual(EmulatorKeyBinding.keyZ.virtualKeySpec?.sdlKeyCode, 122)
        XCTAssertEqual(EmulatorKeyBinding.f5.virtualKeySpec?.sdlKeyCode, 0x4000003E)
        XCTAssertTrue(EmulatorKeyBinding.actionQuickSave.isMacroAction)
        XCTAssertNotNil(EmulatorKeyBinding.actionConfirm.nativeAction)
        XCTAssertEqual(EmulatorKeyBinding.actionBacklog.webAction, "backlog")

        let vn = EmulatorControlProfile.preset(.galgameVN)
        let rpg = EmulatorControlProfile.preset(.rpgClassic)
        let arcade = EmulatorControlProfile.preset(.actionArcade)
        XCTAssertEqual(vn.directionalMode, .dpad)
        XCTAssertEqual(rpg.directionalMode, .analogJoystick)
        XCTAssertFalse(arcade.turboButtons.isEmpty)
        XCTAssertEqual(EmulationSpeedMultiplier.x1.next(), .x1_5)
        XCTAssertEqual(EmulationSpeedMultiplier.x3.next(), .x0_5)
    }

    func testWebSaveStoreMultiSlotSnapshotRoundTrip() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gal-slots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WebSavePersistenceStore(saveDirectory: tmp)
        store.setLocalStorageItem(key: "chapter", value: "ch1")
        store.putIndexedDBItem(database: "rmmzsave", store: "files", key: "slot1", value: ["hp": 100])
        XCTAssertTrue(store.saveSlotSnapshot(slot: 2))

        let meta = store.slotMetadata(slot: 2)
        XCTAssertTrue(meta.exists)
        XCTAssertGreaterThan(meta.sizeBytes, 0)

        // Mutate live state then restore from slot 2
        store.setLocalStorageItem(key: "chapter", value: "ch9")
        store.clearIndexedDBStore(database: "rmmzsave", store: "files")
        XCTAssertEqual(store.snapshotLocalStorage()["chapter"], "ch9")

        XCTAssertTrue(store.loadSlotSnapshot(slot: 2))
        XCTAssertEqual(store.snapshotLocalStorage()["chapter"], "ch1")
        XCTAssertTrue(store.snapshotIndexedDBJSON().contains("\"hp\":100") || store.snapshotIndexedDBJSON().contains("\"hp\" : 100"))

        store.deleteSlotSnapshot(slot: 2)
        XCTAssertFalse(store.slotMetadata(slot: 2).exists)
    }

    @MainActor
    func testAnimeThemeManagerPresetPersistence() {
        let suiteName = "io.galnexus.test.theme.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed creating isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mgr = AnimeThemeManager(defaults: defaults)
        XCTAssertEqual(mgr.preset, .sakuraNight)

        mgr.preset = .cyberSky
        let reloaded = AnimeThemeManager(defaults: defaults)
        XCTAssertEqual(reloaded.preset, .cyberSky)

        reloaded.preset = .sunsetShrine
        let reloaded2 = AnimeThemeManager(defaults: defaults)
        XCTAssertEqual(reloaded2.preset, .sunsetShrine)
    }
}
