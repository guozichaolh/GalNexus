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

    func testCustomResolutionPresetsAndJetsam2048Clamp() {
        XCTAssertEqual(RenderResolutionPreset.r480p.dimensions(customWidth: 0, customHeight: 0).width, 854)
        XCTAssertEqual(RenderResolutionPreset.r480p.dimensions(customWidth: 0, customHeight: 0).height, 480)
        XCTAssertEqual(RenderResolutionPreset.r720p.dimensions(customWidth: 0, customHeight: 0).width, 1280)
        XCTAssertEqual(RenderResolutionPreset.r1080p.dimensions(customWidth: 0, customHeight: 0).height, 1080)
        XCTAssertEqual(RenderResolutionPreset.r800x600.dimensions(customWidth: 0, customHeight: 0).width, 800)

        let over = RenderResolutionPreset.custom.dimensions(customWidth: 4096, customHeight: 3001)
        XCTAssertEqual(over.width, 2048)
        XCTAssertEqual(over.height, 2048)

        let under = RenderResolutionPreset.custom.dimensions(customWidth: 100, customHeight: 50)
        XCTAssertEqual(under.width, 320)
        XCTAssertEqual(under.height, 240)

        let odd = RenderResolutionPreset.custom.dimensions(customWidth: 1281, customHeight: 721)
        XCTAssertEqual(odd.width, 1280)
        XCTAssertEqual(odd.height, 720)
    }

    func testV110LegacyProfileMigrationToV120Defaults() throws {
        let v110JSON = """
        {
          "directionalMode": "dpad",
          "joystickDeadzone": 0.25,
          "overlayOpacity": 0.7,
          "overlayScale": 1.0,
          "hapticFeedbackEnabled": true,
          "showShoulderButtons": true,
          "showFPSOverlay": true,
          "turboButtons": ["btnA"],
          "turboRateHz": 14,
          "keyMappings": ["btnA", "enter"],
          "leftClusterOffset": {"x": 0, "y": 0},
          "rightClusterOffset": {"x": 0, "y": 0},
          "aspectRatioMode": "fit",
          "visualFilterMode": "crtScanlines",
          "emulationSpeed": 1.5
        }
        """
        let decoded = try JSONDecoder().decode(EmulatorControlProfile.self, from: Data(v110JSON.utf8))
        XCTAssertEqual(decoded.directionalMode, .dpad)
        XCTAssertEqual(decoded.emulationSpeed, .x1_5)
        XCTAssertEqual(decoded.visualFilterMode, .crtScanlines)
        XCTAssertEqual(decoded.resolutionPreset, .auto)
        XCTAssertEqual(decoded.customResolutionWidth, 1280)
        XCTAssertEqual(decoded.customResolutionHeight, 720)
        XCTAssertEqual(decoded.scalingFilter, .linear)
        XCTAssertEqual(decoded.frameRateCap, .fps60)
        XCTAssertTrue(decoded.smartIdlePowerSaver)
        XCTAssertEqual(decoded.touchControlMode, .directTouch)
        XCTAssertTrue(decoded.autoSaveOnExit)
        XCTAssertEqual(decoded.autoSaveIntervalMinutes, 3)
        XCTAssertEqual(decoded.audioConfig.latencyPreset, .balanced)
        XCTAssertFalse(decoded.customMacros.isEmpty)
    }

    func testColorAdjustmentAudioConfigAndMacroCodable() throws {
        let rawColor = ColorAdjustmentConfig(brightness: 2.0, contrast: 0.1, saturation: 5.0, gamma: 0.1, sharpness: 2.0)
        let clamped = rawColor.clamped()
        XCTAssertEqual(clamped.brightness, 0.35, accuracy: 0.001)
        XCTAssertEqual(clamped.contrast, 0.6, accuracy: 0.001)
        XCTAssertEqual(clamped.saturation, 1.8, accuracy: 0.001)
        XCTAssertEqual(clamped.gamma, 0.7, accuracy: 0.001)
        XCTAssertEqual(clamped.sharpness, 1.0, accuracy: 0.001)
        XCTAssertTrue(ColorAdjustmentConfig.neutral.isNeutral)

        let audio = EmulatorAudioConfig(volume: 0.65, isMuted: true, latencyPreset: .low, mixWithOthers: true)
        XCTAssertEqual(audio.effectiveGain, 0.0)
        let decodedAudio = try JSONDecoder().decode(EmulatorAudioConfig.self, from: JSONEncoder().encode(audio))
        XCTAssertEqual(decodedAudio, audio)

        let macro = EmulatorMacro(name: "TestCombo", steps: [.keyZ, .actionScreenshot], stepIntervalMs: 120)
        let decodedMacro = try JSONDecoder().decode(EmulatorMacro.self, from: JSONEncoder().encode(macro))
        XCTAssertEqual(decodedMacro, macro)
    }

    func testAutoSaveSlot99RoundTripAndExtendedBindings() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gal-autoslot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WebSavePersistenceStore(saveDirectory: tmp)
        store.setLocalStorageItem(key: "progress", value: "scene_7")
        XCTAssertTrue(store.saveSlotSnapshot(slot: EmulatorControlProfile.autoSaveSlotID))
        let meta = store.slotMetadata(slot: EmulatorControlProfile.autoSaveSlotID)
        XCTAssertTrue(meta.exists)
        XCTAssertGreaterThan(meta.sizeBytes, 0)

        store.setLocalStorageItem(key: "progress", value: "scene_99")
        XCTAssertTrue(store.loadSlotSnapshot(slot: EmulatorControlProfile.autoSaveSlotID))
        XCTAssertEqual(store.snapshotLocalStorage()["progress"], "scene_7")

        XCTAssertEqual(EmulatorKeyBinding.backspace.virtualKeySpec?.sdlKeyCode, 8)
        XCTAssertEqual(EmulatorKeyBinding.alt.virtualKeySpec?.sdlKeyCode, 0x400000E2)
        XCTAssertEqual(EmulatorKeyBinding.home.virtualKeySpec?.sdlKeyCode, 0x4000004A)
        XCTAssertEqual(EmulatorKeyBinding.end.virtualKeySpec?.sdlKeyCode, 0x4000004D)
        XCTAssertTrue(EmulatorKeyBinding.actionPauseToggle.isMacroAction)
        XCTAssertTrue(EmulatorKeyBinding.actionSoftReset.isMacroAction)
    }

    func testNestedArchiveUnwrapHelperStopsAtEngineDir() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("gal-unwrap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let fm = FileManager.default

        let nested = base.appendingPathComponent("Outer/Inner/www", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("<html></html>".utf8).write(to: nested.appendingPathComponent("index.html"))

        let unwrapped = ArchiveImportService.unwrapSingleNestedDirectory(from: base, maxDepth: 3, fm: fm)
        XCTAssertEqual(unwrapped.lastPathComponent, "Inner")
    }

    func testV120LegacyProfileMigrationToV130Defaults() throws {
        let v120JSON = """
        {
          "directionalMode": "analogJoystick",
          "resolutionPreset": "r720p",
          "scalingFilter": "sharpCAS",
          "frameRateCap": 60,
          "smartIdlePowerSaver": true
        }
        """
        let decoded = try JSONDecoder().decode(EmulatorControlProfile.self, from: Data(v120JSON.utf8))
        XCTAssertEqual(decoded.scalingFilter, .sharpCAS)
        XCTAssertTrue(decoded.preventAutoLock)
        XCTAssertEqual(decoded.screenDimOverlayOpacity, 0.0, accuracy: 0.001)
        XCTAssertFalse(decoded.showQuickMacroBar)
        XCTAssertFalse(decoded.leftRightHandSwap)

        let oneHand = EmulatorControlProfile.preset(.oneHandPortrait)
        XCTAssertTrue(oneHand.showQuickMacroBar)
        XCTAssertFalse(oneHand.showShoulderButtons)
    }

    @MainActor
    func testGameEntryLegacyMigrationFavoritesPlaytimeAndSort() throws {
        let legacyJSON = """
        {
          "id": "20000000-0000-0000-0000-000000000001",
          "title": "Legacy VN",
          "detectedEngine": "tyranoscript",
          "storageMode": "localSandbox"
        }
        """
        let entry = try JSONDecoder().decode(GameEntry.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(entry.isFavorite)
        XCTAssertEqual(entry.totalPlayTimeSeconds, 0)
        XCTAssertEqual(entry.formattedPlayTime, "未游玩")
        XCTAssertTrue(entry.tags.isEmpty)
        XCTAssertEqual(entry.userNotes, "")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gal-lib-v130-\(UUID().uuidString)", isDirectory: true)
        let suite = "io.galnexus.test.lib.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: tmp)
            defaults.removePersistentDomain(forName: suite)
        }

        let store = GameLibraryStore(baseDirectory: tmp, defaults: defaults)
        let det = EngineDetectionResult(engine: .tyranoscript, confidence: 1.0, evidence: ["test"])
        let g1 = store.registerSandboxGame(title: "Alpha", folderName: "a", detection: det)
        let g2 = store.registerSandboxGame(title: "Beta", folderName: "b", detection: det)

        store.toggleFavorite(id: g1.id)
        store.recordPlayDuration(id: g2.id, seconds: 7200)
        XCTAssertTrue(store.games.first(where: { $0.id == g1.id })!.isFavorite)
        XCTAssertEqual(store.games.first(where: { $0.id == g2.id })!.formattedPlayTime, "2.0 小时")

        store.sortOption = .favoritesFirst
        XCTAssertEqual(store.sortedGames().first?.id, g1.id)
        store.sortOption = .playTime
        XCTAssertEqual(store.sortedGames().first?.id, g2.id)

        XCTAssertNotNil(store.exportLibraryBackupJSON())
    }

    @MainActor
    func testGlobalDefaultProfilePersistenceAndBatchApply() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gal-defprof-\(UUID().uuidString)", isDirectory: true)
        let suite = "io.galnexus.test.def.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: tmp)
            defaults.removePersistentDomain(forName: suite)
        }

        let store = GameLibraryStore(baseDirectory: tmp, defaults: defaults)
        var global = EmulatorControlProfile()
        global.resolutionPreset = .r1080p
        global.scalingFilter = .sharpCAS
        global.screenDimOverlayOpacity = 0.25
        store.saveGlobalDefaultEmulatorProfile(global)

        let det = EngineDetectionResult(engine: .webgal, confidence: 1.0, evidence: ["test"])
        let imported = store.registerSandboxGame(title: "NewGame", folderName: "ng", detection: det)
        XCTAssertEqual(imported.gestureProfile.emulatorProfile.resolutionPreset, .r1080p)
        XCTAssertEqual(imported.gestureProfile.emulatorProfile.scalingFilter, .sharpCAS)

        global.frameRateCap = .fps30
        store.saveGlobalDefaultEmulatorProfile(global)
        XCTAssertEqual(store.applyGlobalDefaultProfileToAllGames(), 1)
        XCTAssertEqual(store.games.first?.gestureProfile.emulatorProfile.frameRateCap, .fps30)
    }

    func testWebSaveStoreUndoOverwriteBackupRestore() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gal-undo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = WebSavePersistenceStore(saveDirectory: tmp)
        store.setLocalStorageItem(key: "route", value: "true_end")
        XCTAssertTrue(store.saveSlotSnapshot(slot: 1))
        XCTAssertFalse(store.canUndoSlotOverwrite(slot: 1))

        store.setLocalStorageItem(key: "route", value: "bad_end")
        XCTAssertTrue(store.saveSlotSnapshot(slot: 1))
        XCTAssertTrue(store.canUndoSlotOverwrite(slot: 1))

        XCTAssertTrue(store.undoSlotOverwrite(slot: 1))
        XCTAssertFalse(store.canUndoSlotOverwrite(slot: 1))
        XCTAssertTrue(store.loadSlotSnapshot(slot: 1))
        XCTAssertEqual(store.snapshotLocalStorage()["route"], "true_end")
    }

    @MainActor
    func testAllFiveAnimeThemePresetsPersistence() {
        let suiteName = "io.galnexus.test.theme5.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed creating isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AnimeThemePreset.allCases.count, 5)
        let mgr = AnimeThemeManager(defaults: defaults)
        mgr.preset = .moonlightSnow
        XCTAssertEqual(AnimeThemeManager(defaults: defaults).preset, .moonlightSnow)
        mgr.preset = .matchaGarden
        XCTAssertEqual(AnimeThemeManager(defaults: defaults).preset, .matchaGarden)
    }

    @MainActor
    func testAppAppearanceModePersistenceAndColorSchemeMapping() {
        let suiteName = "io.galnexus.test.appearance.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed creating isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mgr = AnimeThemeManager(defaults: defaults)
        XCTAssertEqual(mgr.appearanceMode, .system)
        XCTAssertNil(mgr.appearanceMode.colorScheme)

        mgr.appearanceMode = .light
        XCTAssertEqual(AnimeThemeManager(defaults: defaults).appearanceMode, .light)
        XCTAssertEqual(mgr.appearanceMode.colorScheme, .light)

        mgr.appearanceMode = .dark
        XCTAssertEqual(AnimeThemeManager(defaults: defaults).appearanceMode, .dark)
        XCTAssertEqual(mgr.appearanceMode.colorScheme, .dark)
    }

    @MainActor
    func testArtworkCacheHashFilenameSafetyAndCoverResolution() throws {
        let longPath = String(repeating: "a", count: 500)
        let longURL = URL(string: "https://cdn.example.com/art/\(longPath).png")!
        let key1 = AnimeArtworkService.cacheFileKey(for: longURL)
        let key2 = AnimeArtworkService.cacheFileKey(for: longURL)
        XCTAssertEqual(key1, key2)
        XCTAssertEqual(key1.count, 36) // 32 hex chars + ".img"
        XCTAssertTrue(key1.hasSuffix(".img"))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gal-cover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let renpyIconDir = tmp.appendingPathComponent("game/gui", isDirectory: true)
        try FileManager.default.createDirectory(at: renpyIconDir, withIntermediateDirectories: true)
        let iconURL = renpyIconDir.appendingPathComponent("window_icon.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: iconURL)

        let svc = AnimeArtworkService(cacheRootDirectory: tmp.appendingPathComponent("cache", isDirectory: true))
        XCTAssertEqual(svc.resolveLocalCoverURL(in: tmp)?.lastPathComponent, "window_icon.png")
    }
}
