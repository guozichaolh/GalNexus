import XCTest
@testable import GalNexus

final class EngineDetectorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GalDetectorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeSubdir(_ name: String) throws -> URL {
        let dir = tempRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(_ base: URL, rel: String, data: Data) throws {
        let url = base.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func testDetectsCampAWebEngines() throws {
        // TyranoScript
        let tyrano = try makeSubdir("TyranoGame")
        try writeFile(tyrano, rel: "index.html", data: Data("<html><body>Tyrano</body></html>".utf8))
        try writeFile(tyrano, rel: "tyrano/tyrano.js", data: Data("// tyrano".utf8))
        let rTyrano = EngineDetector.detect(at: tyrano)
        XCTAssertEqual(rTyrano.engine, .tyranoscript)
        XCTAssertEqual(rTyrano.webEntryRelativePath, "index.html")

        // RPG Maker MV inside www/
        let rmmv = try makeSubdir("RMMVGame")
        try writeFile(rmmv, rel: "www/index.html", data: Data("<html></html>".utf8))
        try writeFile(rmmv, rel: "www/js/rpg_core.js", data: Data("// rmmv".utf8))
        let rMV = EngineDetector.detect(at: rmmv)
        XCTAssertEqual(rMV.engine, .rpgMakerMV)
        XCTAssertEqual(rMV.webEntryRelativePath, "www/index.html")

        // RPG Maker MZ
        let rmmz = try makeSubdir("RMMZGame")
        try writeFile(rmmz, rel: "index.html", data: Data("<html></html>".utf8))
        try writeFile(rmmz, rel: "js/rmmz_core.js", data: Data("// rmmz".utf8))
        XCTAssertEqual(EngineDetector.detect(at: rmmz).engine, .rpgMakerMZ)

        // WebGAL
        let webgal = try makeSubdir("WebGALGame")
        try writeFile(webgal, rel: "index.html", data: Data("<html><title>WebGAL</title></html>".utf8))
        try writeFile(webgal, rel: "game/config.txt", data: Data("Title=Demo;".utf8))
        try writeFile(webgal, rel: "game/scene/start.txt", data: Data("intro;".utf8))
        XCTAssertEqual(EngineDetector.detect(at: webgal).engine, .webgal)

        // Monogatari
        let mono = try makeSubdir("MonogatariGame")
        try writeFile(mono, rel: "index.html", data: Data("<html></html>".utf8))
        try writeFile(mono, rel: "js/monogatari.js", data: Data("// mono".utf8))
        XCTAssertEqual(EngineDetector.detect(at: mono).engine, .monogatari)

        // Single-file Twine HTML
        let twineFile = tempRoot.appendingPathComponent("story.html")
        try Data("<html><body><tw-storydata name=\"Demo\"></tw-storydata></body></html>".utf8).write(to: twineFile)
        XCTAssertEqual(EngineDetector.detect(at: twineFile).engine, .twine)
    }

    func testDetectsCampBCDEEnginesAndMagicHeaders() throws {
        // ONScripter + NSLua
        let ons = try makeSubdir("ONSGame")
        try writeFile(ons, rel: "0.txt", data: Data("*define\n".utf8))
        try writeFile(ons, rel: "system.lua", data: Data("-- lua".utf8))
        let rOns = EngineDetector.detect(at: ons)
        XCTAssertEqual(rOns.engine, .onscripter)
        XCTAssertTrue(rOns.variantHint?.contains("NSLua") == true)

        // KiriKiri2 XP3 magic
        let krkr = try makeSubdir("KrkrGame")
        let xp3Header = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01, 0x00])
        try writeFile(krkr, rel: "data.xp3", data: xp3Header)
        XCTAssertEqual(EngineDetector.detect(at: krkr).engine, .kirikiri2)

        // Ren'Py RPA-3.0 magic
        let renpy = try makeSubdir("RenpyGame")
        try writeFile(renpy, rel: "game/archive.rpa", data: Data("RPA-3.0 0000000000000000 00000000\n".utf8))
        XCTAssertEqual(EngineDetector.detect(at: renpy).engine, .renpy)

        // VNDS
        let vnds = try makeSubdir("VNDSGame")
        try writeFile(vnds, rel: "info.txt", data: Data("title=VNDS\n".utf8))
        try writeFile(vnds, rel: "script/main.scr", data: Data("text hello\n".utf8))
        XCTAssertEqual(EngineDetector.detect(at: vnds).engine, .vnds)

        // RealLive
        let rl = try makeSubdir("RealLiveGame")
        try writeFile(rl, rel: "Gameexe.ini", data: Data("#GAMEEXE\n".utf8))
        try writeFile(rl, rel: "Seen.txt", data: Data("seen".utf8))
        XCTAssertEqual(EngineDetector.detect(at: rl).engine, .realLive)

        // AliceSoft System 4
        let sys4 = try makeSubdir("Sys4Game")
        try writeFile(sys4, rel: "Rance.afa", data: Data("AFAH\0\0\0\0".utf8))
        XCTAssertEqual(EngineDetector.detect(at: sys4).engine, .aliceSoftSys4)

        // EasyRPG 2000/2003
        let rm2k = try makeSubdir("RM2KGame")
        try writeFile(rm2k, rel: "RPG_RT.ldb", data: Data([0x01, 0x02]))
        XCTAssertEqual(EngineDetector.detect(at: rm2k).engine, .rpgMaker2k2k3)

        // RPG Maker XP RGSSAD
        let rmxp = try makeSubdir("RMXPGame")
        try writeFile(rmxp, rel: "Game.rgssad", data: Data([0x52, 0x47, 0x53, 0x53, 0x41, 0x44, 0x00, 0x01]))
        XCTAssertEqual(EngineDetector.detect(at: rmxp).engine, .rpgMakerXPVXVXA)

        // Artemis pf8
        let artemis = try makeSubdir("ArtemisGame")
        try writeFile(artemis, rel: "root.pfs", data: Data("pf8\0".utf8))
        XCTAssertEqual(EngineDetector.detect(at: artemis).engine, .artemis)

        // CatSystem2 KIF + .fes loose
        let cs2 = try makeSubdir("CS2Game")
        try writeFile(cs2, rel: "scene.int", data: Data("KIF\0".utf8))
        XCTAssertEqual(EngineDetector.detect(at: cs2).engine, .catSystem2)

        let cs2Fes = try makeSubdir("CS2FesGame")
        try writeFile(cs2Fes, rel: "flow.fes", data: Data("#START\n".utf8))
        XCTAssertEqual(EngineDetector.detect(at: cs2Fes).engine, .catSystem2)

        // BGI BURIKO ARC20 + ipl._bp
        let bgi = try makeSubdir("BGIGame")
        try writeFile(bgi, rel: "data01000.arc", data: Data("BURIKO ARC20".utf8))
        XCTAssertEqual(EngineDetector.detect(at: bgi).engine, .bgiEthornell)

        let bgiBp = try makeSubdir("BGIIplGame")
        try writeFile(bgiBp, rel: "ipl._bp", data: Data("BurikoCompiledScriptVer1.00\0".utf8))
        XCTAssertEqual(EngineDetector.detect(at: bgiBp).engine, .bgiEthornell)

        // SiglusEngine
        let siglus = try makeSubdir("SiglusGame")
        try writeFile(siglus, rel: "Scene.pck", data: Data([0x00, 0x01]))
        XCTAssertEqual(EngineDetector.detect(at: siglus).engine, .siglus)

        // YU-RIS YPF
        let yuris = try makeSubdir("YurisGame")
        try writeFile(yuris, rel: "pac/bn.ypf", data: Data("YPF\0".utf8))
        XCTAssertEqual(EngineDetector.detect(at: yuris).engine, .yuris)

        // Tier 2 Closed-Source Windows PE fallback
        let winDir = try makeSubdir("Win32Only")
        try writeFile(winDir, rel: "GalGame.exe", data: Data([0x4D, 0x5A, 0x90, 0x00]))
        XCTAssertEqual(EngineDetector.detect(at: winDir).engine, .windowsPE)
    }

    func testAPKSmartHijackAndTier3Classification() {
        // Tier 1 APK Hijack: RPG Maker MZ Cordova APK
        let rmmzAPK = EngineDetector.detectArchiveEntries([
            "AndroidManifest.xml",
            "classes.dex",
            "assets/www/index.html",
            "assets/www/js/rmmz_core.js"
        ])
        XCTAssertEqual(rmmzAPK.engine, .rpgMakerMZ)
        XCTAssertTrue(rmmzAPK.isAPKHijack)
        XCTAssertEqual(rmmzAPK.apkPayloadSubpath, "assets/www")

        // Tier 1 APK Hijack: Tyrano APK
        let tyranoAPK = EngineDetector.detectArchiveEntries([
            "AndroidManifest.xml",
            "assets/index.html",
            "assets/tyrano/tyrano.js"
        ])
        XCTAssertEqual(tyranoAPK.engine, .tyranoscript)
        XCTAssertTrue(tyranoAPK.isAPKHijack)
        XCTAssertEqual(tyranoAPK.apkPayloadSubpath, "assets")

        // Tier 1 APK Hijack: KiriKiri / Ren'Py / ONScripter
        let krkrAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/data.xp3", "lib/arm64-v8a/libkrkr.so"])
        XCTAssertEqual(krkrAPK.engine, .kirikiri2)
        XCTAssertTrue(krkrAPK.isAPKHijack)
        XCTAssertTrue(krkrAPK.engine.isPlayableInCurrentBuild)

        let krkrSubAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/data/startup.tjs", "lib/arm64-v8a/libtvp.so"])
        XCTAssertEqual(krkrSubAPK.engine, .kirikiri2)
        XCTAssertTrue(krkrSubAPK.isAPKHijack)
        XCTAssertEqual(krkrSubAPK.apkPayloadSubpath, "assets/data")
        XCTAssertTrue(EngineType.kirikiriZ.isPlayableInCurrentBuild)

        let renpyAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/renpy/main.py", "lib/arm64-v8a/librenpython.so"])
        XCTAssertEqual(renpyAPK.engine, .renpy)
        XCTAssertTrue(renpyAPK.isAPKHijack)
        XCTAssertTrue(renpyAPK.engine.isPlayableInCurrentBuild)

        let renpyRaptAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/x-game/x-script.rpyc"])
        XCTAssertEqual(renpyRaptAPK.engine, .renpy)
        XCTAssertTrue(renpyRaptAPK.isAPKHijack)
        XCTAssertEqual(renpyRaptAPK.apkPayloadSubpath, "assets")

        let onsAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/0.txt", "lib/armeabi-v7a/libonscripter.so"])
        XCTAssertEqual(onsAPK.engine, .onscripter)
        XCTAssertTrue(onsAPK.isAPKHijack)

        let rlAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/Gameexe.ini", "assets/SEEN.TXT"])
        XCTAssertEqual(rlAPK.engine, .avg32)
        XCTAssertTrue(rlAPK.isAPKHijack)
        XCTAssertTrue(rlAPK.engine.isPlayableInCurrentBuild)

        let xsysAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/RanceSA.ALD"])
        XCTAssertEqual(xsysAPK.engine, .aliceSoftSys3)
        XCTAssertTrue(xsysAPK.isAPKHijack)
        XCTAssertTrue(xsysAPK.engine.isPlayableInCurrentBuild)

        let xsys4APK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/System40.ini", "assets/Rance10.ain", "lib/arm64-v8a/libxsystem4.so"])
        XCTAssertEqual(xsys4APK.engine, .aliceSoftSys4)
        XCTAssertTrue(xsys4APK.isAPKHijack)
        XCTAssertTrue(xsys4APK.engine.isPlayableInCurrentBuild)

        let mkxpAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/Game.rgss3a", "assets/Data/Scripts.rvdata2", "lib/arm64-v8a/libmkxp-z.so"])
        XCTAssertEqual(mkxpAPK.engine, .rpgMakerXPVXVXA)
        XCTAssertTrue(mkxpAPK.isAPKHijack)
        XCTAssertTrue(mkxpAPK.engine.isPlayableInCurrentBuild)

        let artemisAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/root.pfs", "lib/arm64-v8a/libartemis.so"])
        XCTAssertEqual(artemisAPK.engine, .artemis)
        XCTAssertTrue(artemisAPK.isAPKHijack)
        XCTAssertEqual(artemisAPK.apkPayloadSubpath, "assets")
        XCTAssertTrue(EngineType.artemis.isPlayableInCurrentBuild)
        XCTAssertTrue(EngineType.catSystem2.isPlayableInCurrentBuild)
        XCTAssertTrue(EngineType.bgiEthornell.isPlayableInCurrentBuild)

        let siglusAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/Scene.pck", "assets/Gameexe.dat"])
        XCTAssertEqual(siglusAPK.engine, .siglus)
        XCTAssertTrue(siglusAPK.isAPKHijack)
        XCTAssertEqual(siglusAPK.apkPayloadSubpath, "assets")
        XCTAssertTrue(EngineType.siglus.isPlayableInCurrentBuild)

        let yurisAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/data.ypf", "lib/arm64-v8a/libyu_host_android.so"])
        XCTAssertEqual(yurisAPK.engine, .yuris)
        XCTAssertTrue(yurisAPK.isAPKHijack)
        XCTAssertEqual(yurisAPK.apkPayloadSubpath, "assets")
        XCTAssertTrue(EngineType.yuris.isPlayableInCurrentBuild)

        let bgiAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/BGI.gdb"])
        XCTAssertEqual(bgiAPK.engine, .bgiEthornell)
        XCTAssertTrue(bgiAPK.isAPKHijack)

        let cs2APK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "assets/scene.int", "assets/flow.fes"])
        XCTAssertEqual(cs2APK.engine, .catSystem2)
        XCTAssertTrue(cs2APK.isAPKHijack)

        XCTAssertTrue(EngineType.rpgMaker2k2k3.isPlayableInCurrentBuild)
        XCTAssertTrue(EngineType.realLive.isPlayableInCurrentBuild)

        // Tier 3 Android-Exclusive: Unity arm64 vs armeabi-v7a, and Godot
        let unity64 = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "lib/arm64-v8a/libunity.so", "lib/arm64-v8a/libil2cpp.so"])
        XCTAssertEqual(unity64.engine, .androidUnity)
        XCTAssertFalse(unity64.isAPKHijack)
        XCTAssertEqual(unity64.variantHint, "arm64-v8a")

        let unity32 = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "lib/armeabi-v7a/libunity.so"])
        XCTAssertEqual(unity32.engine, .androidUnity)
        XCTAssertTrue(unity32.variantHint?.contains("armeabi-v7a") == true)

        let godotAPK = EngineDetector.detectArchiveEntries(["AndroidManifest.xml", "lib/arm64-v8a/libgodot_android.so"])
        XCTAssertEqual(godotAPK.engine, .androidGodot)
        XCTAssertFalse(godotAPK.isAPKHijack)
    }
}
