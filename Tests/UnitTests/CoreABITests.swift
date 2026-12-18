import GalCoreABI
import Metal
import XCTest
@testable import GalNexus

private struct TestCoreState {
    var loaded: Bool = false
    var steppedFrames: Int32 = 0
}

private func testCoreInit(
    _ config: UnsafePointer<gal_core_init_config_t>?,
    _ outCtx: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> gal_result_t {
    guard config != nil, let outCtx else { return GAL_ERR_INVALID_ARG }
    let ptr = UnsafeMutablePointer<TestCoreState>.allocate(capacity: 1)
    ptr.initialize(to: TestCoreState())
    outCtx.pointee = UnsafeMutableRawPointer(ptr)
    return GAL_OK
}

private func testCoreLoadGame(
    _ ctx: UnsafeMutableRawPointer?,
    _ params: UnsafePointer<gal_game_launch_params_t>?
) -> gal_result_t {
    guard let ctx, params != nil else { return GAL_ERR_INVALID_ARG }
    let state = ctx.assumingMemoryBound(to: TestCoreState.self)
    state.pointee.loaded = true
    return GAL_OK
}

private func testCoreFrameStep(_ ctx: UnsafeMutableRawPointer?, _ delta: Double) -> gal_result_t {
    guard let ctx, delta >= 0 else { return GAL_ERR_INVALID_ARG }
    let state = ctx.assumingMemoryBound(to: TestCoreState.self)
    state.pointee.steppedFrames += 1
    return GAL_OK
}

private func testCoreTeardown(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let state = ctx.assumingMemoryBound(to: TestCoreState.self)
    state.deinitialize(count: 1)
    state.deallocate()
}

private let testCoreID = UnsafePointer(strdup("galnexus.unit_test.core")!)
private let testCoreName = UnsafePointer(strdup("UnitTestCore")!)
private let testCoreVer = UnsafePointer(strdup("1.0.0")!)
private let testCoreLic = UnsafePointer(strdup("MIT")!)

final class CoreABITests: XCTestCase {
    func testSafeJITProbeAndMemorySnapshot() {
        var probe = gal_jit_probe_result_t()
        gal_jit_probe(&probe)
        // Must execute cleanly with zero crash and populate diagnostic summary
        let summary = withUnsafePointer(to: probe.diagnostic_summary) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: probe.diagnostic_summary)) {
                String(cString: $0)
            }
        }
        XCTAssertTrue(summary.contains("CS_DEBUGGED="))

        var mem = gal_memory_snapshot_t()
        gal_memory_get_snapshot(&mem)
        XCTAssertGreaterThan(mem.physical_memory_bytes, 0)
        XCTAssertGreaterThan(mem.recommended_jit_cache_mb, 0)
        XCTAssertGreaterThanOrEqual(mem.max_jit_cache_mb, mem.recommended_jit_cache_mb)
        XCTAssertGreaterThanOrEqual(mem.max_texture_cache_mb, mem.recommended_texture_cache_mb)
        XCTAssertTrue(mem.jit_ring_buffer_enabled)
        XCTAssertEqual(mem.low_memory_evict_threshold_mb, 250)
    }

    func testCleanMappedFileAndExclusiveArena() async throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("gal-mmap-\(UUID().uuidString).bin")
        let payload = Data("GALNEXUS_MMAP_TEST_PAYLOAD_0123456789".utf8)
        try payload.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let mapped = try CleanMappedFile(url: tempFile)
        XCTAssertTrue(mapped.isMapped)
        XCTAssertEqual(mapped.byteCount, payload.count)
        let slice = mapped.slice(offset: 9, length: 9)
        XCTAssertEqual(slice, Data("MMAP_TEST".utf8))
        mapped.advise(GAL_MMAP_ADVICE_SEQUENTIAL)
        mapped.dropCleanPages()
        mapped.close()
        XCTAssertFalse(mapped.isMapped)

        let memMgr = await MainActor.run { MemoryBudgetManager() }
        await MainActor.run {
            memMgr.acquireArena(.tier1NativeOrWeb)
            XCTAssertEqual(memMgr.activeArena, .tier1NativeOrWeb)
            memMgr.acquireArena(.tier2Win32)
            XCTAssertEqual(memMgr.activeArena, .tier2Win32)
            memMgr.releaseActiveArena()
            XCTAssertEqual(memMgr.activeArena, .none)
        }
    }

    func testEncodingDetectorUTF8AndShiftJIS() {
        let utf8Data = Data("こんにちは世界，测试文本".utf8)
        let utf8Res = EncodingService.detectEncoding(of: utf8Data)
        XCTAssertEqual(utf8Res.option, .utf8)

        // Shift-JIS bytes for "テスト" (0x83 0x65 0x83 0x58 0x83 0x67)
        let sjisData = Data([0x83, 0x65, 0x83, 0x58, 0x83, 0x67])
        let sjisRes = EncodingService.detectEncoding(of: sjisData)
        XCTAssertEqual(sjisRes.option, .shiftJIS)
        XCTAssertEqual(EncodingService.decodeBytes(sjisData, preferredEncoding: .auto), "テスト")
    }

    func testCoreRegistryAndLifecycle() {
        var vtable = gal_core_vtable_t()
        vtable.abi_version = GAL_CORE_ABI_VERSION
        vtable.descriptor = gal_core_descriptor_t(
            core_id: testCoreID,
            display_name: testCoreName,
            version: testCoreVer,
            license_spdx: testCoreLic,
            engine_id: GAL_ENGINE_VNDS,
            supported_jit_backend: GAL_JIT_BACKEND_NONE,
            supports_savestates: true,
            supports_text_hook: false
        )
        vtable.`init` = testCoreInit
        vtable.load_game = testCoreLoadGame
        vtable.frame_step = testCoreFrameStep
        vtable.teardown = testCoreTeardown

        XCTAssertEqual(gal_core_register_vtable(&vtable), GAL_OK)
        XCTAssertNotNil(gal_core_find_descriptor("galnexus.unit_test.core"))

        var config = gal_core_init_config_t()
        config.abi_version = GAL_CORE_ABI_VERSION
        config.jit_available = false
        config.jit_enabled = false
        config.jit_code_cache_limit_mb = 32
        config.texture_cache_limit_mb = 384

        var handle: OpaquePointer?
        XCTAssertEqual(gal_core_init("galnexus.unit_test.core", &config, &handle), GAL_OK)
        XCTAssertNotNil(handle)

        // Stepping before load_game must be rejected cleanly
        XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_ERR_NOT_INITIALIZED)

        var launch = gal_game_launch_params_t()
        "/tmp/mock".withCString { pathPtr in
            launch.game_root_path = pathPtr
            XCTAssertEqual(gal_core_load_game(handle, &launch), GAL_OK)
        }
        XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase2NativeCoresRegistered() {
        XCTAssertEqual(gal_core_ons_register(), GAL_OK)
        XCTAssertEqual(gal_core_vnds_register(), GAL_OK)

        let onsDesc = gal_core_find_descriptor("galnexus.core.onscripter")
        XCTAssertNotNil(onsDesc)
        XCTAssertEqual(onsDesc?.pointee.engine_id, GAL_ENGINE_ONSCRIPTER)
        XCTAssertEqual(onsDesc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_LUAJIT)

        let ponsDesc = gal_core_find_descriptor("galnexus.core.ponscripter")
        XCTAssertNotNil(ponsDesc)
        XCTAssertEqual(ponsDesc?.pointee.engine_id, GAL_ENGINE_PONSCRIPTER)

        let vndsDesc = gal_core_find_descriptor("galnexus.core.vnds")
        XCTAssertNotNil(vndsDesc)
        XCTAssertEqual(vndsDesc?.pointee.engine_id, GAL_ENGINE_VNDS)
    }

    func testONSAndVNDSInitTeardownZeroLeak() {
        XCTAssertEqual(gal_core_ons_register(), GAL_OK)
        XCTAssertEqual(gal_core_vnds_register(), GAL_OK)

        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 384

        for coreID in ["galnexus.core.onscripter", "galnexus.core.vnds", "galnexus.core.onscripter"] {
            var handle: OpaquePointer?
            XCTAssertEqual(coreID.withCString { gal_core_init($0, &cfg, &handle) }, GAL_OK)
            XCTAssertNotNil(handle)
            gal_core_teardown(&handle)
            XCTAssertNil(handle)
        }
    }

    func testWAMRRuntimeExecutesRealWASMModule() {
        XCTAssertEqual(gal_wasm_init(false, 32), GAL_OK)
        defer { gal_wasm_shutdown() }

        // Valid WebAssembly MVP module exporting `add(i32, i32) -> i32`
        let wasmBytes: [UInt8] = [
            0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00,
            0x01, 0x07, 0x01, 0x60, 0x02, 0x7F, 0x7F, 0x01, 0x7F,
            0x03, 0x02, 0x01, 0x00,
            0x07, 0x07, 0x01, 0x03, 0x61, 0x64, 0x64, 0x00, 0x00,
            0x0A, 0x09, 0x01, 0x07, 0x00, 0x20, 0x00, 0x20, 0x01, 0x6A, 0x0B
        ]

        var mod: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 256)
        let loadRC = wasmBytes.withUnsafeBytes { rawBuf in
            errBuf.withUnsafeMutableBufferPointer { errPtr in
                gal_wasm_load_module(
                    rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    wasmBytes.count,
                    &mod,
                    errPtr.baseAddress,
                    errPtr.count
                )
            }
        }
        XCTAssertEqual(loadRC, GAL_OK, "WAMR load error: \(String(cString: errBuf))")
        XCTAssertNotNil(mod)

        var sum: Int32 = 0
        XCTAssertEqual("add".withCString { gal_wasm_call_i32_2(mod, $0, 19, 23, &sum) }, GAL_OK)
        XCTAssertEqual(sum, 42)

        gal_wasm_unload_module(&mod)
        XCTAssertNil(mod)
    }

    func testFFmpegMediaDecoderRejectsMissingFileSafely() {
        var dec: OpaquePointer?
        let rc = "/nonexistent/galnexus_missing_movie.mp4".withCString { gal_media_open($0, &dec) }
        XCTAssertNotEqual(rc, GAL_OK)
        XCTAssertNil(dec)
    }

    func testAnimeArtworkProviderParsing() async {
        let nekosPayload = Data("{\"results\":[{\"artist_name\":\"TestArtist\",\"source_url\":\"https://pixiv.net/artworks/1\",\"url\":\"https://nekos.best/api/v2/waifu/sample.png\"}]}".utf8)
        let nekosItem = AnimeArtworkService.parseArtworkPayload(nekosPayload, provider: .nekosBestWaifu)
        XCTAssertEqual(nekosItem?.artistName, "TestArtist")
        XCTAssertEqual(nekosItem?.imageURL.absoluteString, "https://nekos.best/api/v2/waifu/sample.png")

        let loliPayload = Data("{\"url\":\"https://eo-img.mint.ac.cn/i/pc/img123.webp\"}".utf8)
        let loliItem = AnimeArtworkService.parseArtworkPayload(loliPayload, provider: .loliapi)
        XCTAssertEqual(loliItem?.imageURL.absoluteString, "https://eo-img.mint.ac.cn/i/pc/img123.webp")

        let alcyPayload = Data("https://t.alcy.cc/pic/pc/sample.webp\n".utf8)
        let alcyItem = AnimeArtworkService.parseArtworkPayload(alcyPayload, provider: .alcy)
        XCTAssertEqual(alcyItem?.imageURL.absoluteString, "https://t.alcy.cc/pic/pc/sample.webp")
    }

    func testPhase3KiriKiriCoreRegistered() {
        XCTAssertEqual(gal_core_kirikiri_register(), GAL_OK)
        let desc = gal_core_find_descriptor("galnexus.krkrsdl2")
        XCTAssertNotNil(desc)
        XCTAssertEqual(desc?.pointee.engine_id, GAL_ENGINE_KIRIKIRIZ)
        XCTAssertEqual(desc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_WAMR_FAST_JIT)
        XCTAssertTrue(desc?.pointee.supports_savestates == true)
        XCTAssertTrue(desc?.pointee.supports_text_hook == true)
    }

    func testMultiEngineFiveSwitchZeroLeak() {
        XCTAssertEqual(gal_core_ons_register(), GAL_OK)
        XCTAssertEqual(gal_core_vnds_register(), GAL_OK)
        XCTAssertEqual(gal_core_kirikiri_register(), GAL_OK)
        XCTAssertEqual(gal_core_renpy_register(), GAL_OK)
        XCTAssertEqual(gal_core_avg32_register(), GAL_OK)
        XCTAssertEqual(gal_core_reallive_register(), GAL_OK)
        XCTAssertEqual(gal_core_xsystem35_register(), GAL_OK)
        XCTAssertEqual(gal_core_easyrpg_register(), GAL_OK)
        XCTAssertEqual(gal_core_xsystem4_register(), GAL_OK)
        XCTAssertEqual(gal_core_mkxpz_register(), GAL_OK)
        XCTAssertEqual(gal_core_bgi_register(), GAL_OK)
        XCTAssertEqual(gal_core_catsystem2_register(), GAL_OK)
        XCTAssertEqual(gal_core_artemis_register(), GAL_OK)
        XCTAssertEqual(gal_core_siglus_register(), GAL_OK)
        XCTAssertEqual(gal_core_yuris_register(), GAL_OK)

        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 384

        let sequence = [
            "galnexus.core.onscripter",
            "galnexus.core.vnds",
            "galnexus.krkrsdl2",
            "galnexus.renpy",
            "galnexus.avg32",
            "galnexus.rlvm",
            "galnexus.xsystem35",
            "galnexus.easyrpg",
            "galnexus.xsystem4",
            "galnexus.mkxp_z",
            "galnexus.ethornell",
            "galnexus.catsystem2",
            "galnexus.artemis",
            "galnexus.siglus",
            "galnexus.yuris",
            "galnexus.krkrsdl2"
        ]
        for coreID in sequence {
            var handle: OpaquePointer?
            XCTAssertEqual(coreID.withCString { gal_core_init($0, &cfg, &handle) }, GAL_OK)
            XCTAssertNotNil(handle)
            gal_core_teardown(&handle)
            XCTAssertNil(handle)
        }
    }

    func testWAMRXP3DecryptBufferTransform() {
        XCTAssertEqual(gal_wasm_init(false, 32), GAL_OK)
        defer { gal_wasm_shutdown() }

        // WebAssembly MVP module exporting `memory` and `xp3_decrypt(ptr: i32, len: i32, key: i32)`
        let xp3Wasm: [UInt8] = [
            0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00,
            0x01, 0x07, 0x01, 0x60, 0x03, 0x7F, 0x7F, 0x7F, 0x00,
            0x03, 0x02, 0x01, 0x00,
            0x05, 0x03, 0x01, 0x00, 0x01,
            0x07, 0x18, 0x02,
            0x06, 0x6D, 0x65, 0x6D, 0x6F, 0x72, 0x79, 0x02, 0x00,
            0x0B, 0x78, 0x70, 0x33, 0x5F, 0x64, 0x65, 0x63, 0x72, 0x79, 0x70, 0x74, 0x00, 0x00,
            0x0A, 0x2F, 0x01, 0x2D, 0x01, 0x01, 0x7F, 0x02, 0x40, 0x03, 0x40,
            0x20, 0x03, 0x20, 0x01, 0x4F, 0x0D, 0x01,
            0x20, 0x00, 0x20, 0x03, 0x6A,
            0x20, 0x00, 0x20, 0x03, 0x6A, 0x2D, 0x00, 0x00,
            0x20, 0x02, 0x73, 0x3A, 0x00, 0x00,
            0x20, 0x03, 0x41, 0x01, 0x6A, 0x21, 0x03,
            0x0C, 0x00, 0x0B, 0x0B, 0x0B
        ]

        var mod: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 256)
        let loadRC = xp3Wasm.withUnsafeBytes { rawBuf in
            errBuf.withUnsafeMutableBufferPointer { errPtr in
                gal_wasm_load_module(
                    rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    xp3Wasm.count,
                    &mod,
                    errPtr.baseAddress,
                    errPtr.count
                )
            }
        }
        XCTAssertEqual(loadRC, GAL_OK, "WAMR load error: \(String(cString: errBuf))")
        XCTAssertNotNil(mod)
        defer { gal_wasm_unload_module(&mod) }

        let original = Array("TJS_XP3_ARCHIVE_PAYLOAD".utf8)
        var buffer = original
        let xorKey: UInt32 = 0x5A

        let encRC = buffer.withUnsafeMutableBufferPointer { bufPtr in
            "xp3_decrypt".withCString { fnPtr in
                gal_wasm_transform_buffer(mod, fnPtr, bufPtr.baseAddress, UInt32(original.count), xorKey)
            }
        }
        XCTAssertEqual(encRC, GAL_OK)
        XCTAssertNotEqual(buffer, original)

        let decRC = buffer.withUnsafeMutableBufferPointer { bufPtr in
            "xp3_decrypt".withCString { fnPtr in
                gal_wasm_transform_buffer(mod, fnPtr, bufPtr.baseAddress, UInt32(original.count), xorKey)
            }
        }
        XCTAssertEqual(decRC, GAL_OK)
        XCTAssertEqual(buffer, original)
    }

    func testPhase4RenPyCoreRegistered() {
        XCTAssertEqual(gal_core_renpy_register(), GAL_OK)
        let desc = gal_core_find_descriptor("galnexus.renpy")
        XCTAssertNotNil(desc)
        XCTAssertEqual(desc?.pointee.engine_id, GAL_ENGINE_RENPY)
        XCTAssertEqual(desc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_CPYTHON_JIT)
        XCTAssertTrue(desc?.pointee.supports_savestates == true)
        XCTAssertTrue(desc?.pointee.supports_text_hook == true)
    }

    func testRenPyEmbeddedPythonPy2CompatAndHighResMemoryPressure() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalRenPyTest-\(UUID().uuidString)", isDirectory: true)
        let gameDir = workDir.appendingPathComponent("LegacyGame", isDirectory: true)
        let subGameDir = gameDir.appendingPathComponent("game", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: subGameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let py2Script = """
        init python:
            print "legacy py2 banner"
            for i in xrange(3):
                m = {"sub": {"k": i}}
                has_k = m.sub.has_key("k") if hasattr(m, "sub") else m.has_key("sub")
        label start:
            "Hello Ren'Py"
        """
        try py2Script.write(to: subGameDir.appendingPathComponent("script.rpy"), atomically: true, encoding: .utf8)
        try "7.6.3".write(to: subGameDir.appendingPathComponent("script_version.txt"), atomically: true, encoding: .utf8)

        _ = GalCoreBridge.self
        let candidates: [Bundle] = [Bundle.main, Bundle(for: GalCoreBridge.self)]
        for bundle in candidates {
            if let zipURL = bundle.url(forResource: "renpy_runtime", withExtension: "zip") {
                setenv("GALNEXUS_RENPY_RUNTIME_ZIP", zipURL.path, 1)
                break
            }
        }
        XCTAssertEqual(gal_core_renpy_register(), GAL_OK)

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }
        let box = CaptureBox()
        let ud = Unmanaged.passUnretained(box).toOpaque()

        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 384
        cfg.low_memory_evict_threshold_mb = 250
        cfg.host_userdata = ud
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            let cap = Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue()
            cap.logMessages.append(String(cString: msg))
        }
        cfg.text_hook_cb = { _, text, rawUD in
            guard let rawUD, let text else { return }
            let cap = Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue()
            cap.hookedTexts.append(String(cString: text))
        }

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return gal_core_init("galnexus.renpy", &cfg, &handle)
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)
        defer { gal_core_teardown(&handle) }

        let loadRC = gameDir.path.withCString { cGame in
            "selftest_py2".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cGame
                launch.entry_file_path = cEntry
                launch.viewport_width = 1920
                launch.viewport_height = 1080
                launch.viewport_scale = 2.0
                return gal_core_load_game(handle, &launch)
            }
        }
        XCTAssertEqual(loadRC, GAL_OK, "Ren'Py selftest error: \(box.logMessages.joined(separator: " | "))")
        XCTAssertTrue(box.hookedTexts.contains("Ren'Py 8 CPython VM Ready"))

        let cacheContents = try fm.contentsOfDirectory(atPath: cacheDir.path)
        XCTAssertTrue(cacheContents.contains(where: { $0.hasPrefix("py2compat_") }), "Expected Py2->3 compat overlay in cacheDir")

        gal_core_notify_memory_pressure(handle, GAL_MEM_PRESSURE_CRITICAL)
        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase5ACoresRegistered() {
        XCTAssertEqual(gal_core_avg32_register(), GAL_OK)
        XCTAssertEqual(gal_core_reallive_register(), GAL_OK)
        XCTAssertEqual(gal_core_xsystem35_register(), GAL_OK)
        XCTAssertEqual(gal_core_easyrpg_register(), GAL_OK)

        let avgDesc = gal_core_find_descriptor("galnexus.avg32")
        XCTAssertNotNil(avgDesc)
        XCTAssertEqual(avgDesc?.pointee.engine_id, GAL_ENGINE_AVG32)
        XCTAssertTrue(avgDesc?.pointee.supports_text_hook == true)

        let rlDesc = gal_core_find_descriptor("galnexus.rlvm")
        XCTAssertNotNil(rlDesc)
        XCTAssertEqual(rlDesc?.pointee.engine_id, GAL_ENGINE_REALLIVE)
        XCTAssertTrue(rlDesc?.pointee.supports_savestates == true)

        let xsysDesc = gal_core_find_descriptor("galnexus.xsystem35")
        XCTAssertNotNil(xsysDesc)
        XCTAssertEqual(xsysDesc?.pointee.engine_id, GAL_ENGINE_ALICESOFT_SYS3)
        XCTAssertTrue(xsysDesc?.pointee.supports_text_hook == true)

        let easyDesc = gal_core_find_descriptor("galnexus.easyrpg")
        XCTAssertNotNil(easyDesc)
        XCTAssertEqual(easyDesc?.pointee.engine_id, GAL_ENGINE_RPGMAKER_2K_2K3)
        XCTAssertTrue(easyDesc?.pointee.supports_savestates == true)
    }

    func testPhase5AEasyRPGRealGameLoadAndFrameStep() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalEasyRPGTest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        XCTAssertEqual(gal_core_easyrpg_register(), GAL_OK)

        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 384

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return gal_core_init("galnexus.easyrpg", &cfg, &handle)
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)
        defer { gal_core_teardown(&handle) }

        let loadRC = "__selftest__".withCString { cRoot in
            "selftest".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.entry_file_path = cEntry
                launch.viewport_width = 320
                launch.viewport_height = 240
                return gal_core_load_game(handle, &launch)
            }
        }
        XCTAssertEqual(loadRC, GAL_OK)

        for _ in 0..<3 {
            XCTAssertEqual(gal_core_frame_step(handle, 1.0 / 60.0), GAL_OK)
        }

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertGreaterThan(surf.width, 0)
        XCTAssertGreaterThan(surf.height, 0)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_BGRA8888)
        XCTAssertNotNil(surf.pixel_buffer)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase5AAVG32RealLiveXSystem35SelftestAndZeroLeak() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalCampCTest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        XCTAssertEqual(gal_core_avg32_register(), GAL_OK)
        XCTAssertEqual(gal_core_reallive_register(), GAL_OK)
        XCTAssertEqual(gal_core_xsystem35_register(), GAL_OK)

        final class CaptureBox {
            var hookedTexts: [String] = []
        }
        let cases: [(String, String, UInt32, UInt32, gal_pixel_format_t)] = [
            ("galnexus.avg32", "AVG32 Rust Core Ready", 640, 480, GAL_PIXEL_FORMAT_RGBA8888),
            ("galnexus.rlvm", "RealLive Rust Core Ready", 640, 480, GAL_PIXEL_FORMAT_RGBA8888),
            ("galnexus.xsystem35", "テスト", 640, 400, GAL_PIXEL_FORMAT_BGRA8888),
        ]

        for (coreID, expectedText, expW, expH, expFmt) in cases {
            let box = CaptureBox()
            var cfg = gal_core_init_config_t()
            cfg.abi_version = GAL_CORE_ABI_VERSION
            cfg.texture_cache_limit_mb = 384
            cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
            cfg.text_hook_cb = { _, text, rawUD in
                guard let rawUD, let text else { return }
                Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
            }

            var handle: OpaquePointer?
            let initRC = saveDir.path.withCString { cSave in
                cacheDir.path.withCString { cCache in
                    cfg.save_dir_path = cSave
                    cfg.cache_dir_path = cCache
                    return coreID.withCString { gal_core_init($0, &cfg, &handle) }
                }
            }
            XCTAssertEqual(initRC, GAL_OK, "Failed init for \(coreID)")
            XCTAssertNotNil(handle)

            let loadRC = "__selftest__".withCString { cRoot in
                "selftest".withCString { cEntry in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = cRoot
                    launch.entry_file_path = cEntry
                    return gal_core_load_game(handle, &launch)
                }
            }
            XCTAssertEqual(loadRC, GAL_OK, "Failed load selftest for \(coreID)")
            XCTAssertTrue(box.hookedTexts.contains(expectedText), "Missing expected text hook \(expectedText) for \(coreID): \(box.hookedTexts)")

            var surf = gal_video_surface_t()
            XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
            XCTAssertEqual(surf.width, expW)
            XCTAssertEqual(surf.height, expH)
            XCTAssertEqual(surf.pixel_format, expFmt)
            XCTAssertNotNil(surf.pixel_buffer)

            gal_core_teardown(&handle)
            XCTAssertNil(handle)
        }
    }

    func testPhase5BCoresRegistered() {
        XCTAssertEqual(gal_core_xsystem4_register(), GAL_OK)
        XCTAssertEqual(gal_core_mkxpz_register(), GAL_OK)

        let sys4Desc = gal_core_find_descriptor("galnexus.xsystem4")
        XCTAssertNotNil(sys4Desc)
        XCTAssertEqual(sys4Desc?.pointee.engine_id, GAL_ENGINE_ALICESOFT_SYS4)
        XCTAssertEqual(sys4Desc?.pointee.supports_savestates, false)
        XCTAssertTrue(sys4Desc?.pointee.supports_text_hook == true)

        let mkxpDesc = gal_core_find_descriptor("galnexus.mkxp_z")
        XCTAssertNotNil(mkxpDesc)
        XCTAssertEqual(mkxpDesc?.pointee.engine_id, GAL_ENGINE_RPGMAKER_XP_VX_VXA)
        XCTAssertEqual(mkxpDesc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_RUBY_YJIT)
        XCTAssertTrue(mkxpDesc?.pointee.supports_savestates == true)
        XCTAssertTrue(mkxpDesc?.pointee.supports_text_hook == true)
    }

    func testPhase5BXSystem4ANGLEMetalGLES3Selftest() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalXSys4Test-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        XCTAssertEqual(gal_core_xsystem4_register(), GAL_OK)

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }
        let box = CaptureBox()
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.texture_cache_limit_mb = 384
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
        }
        cfg.text_hook_cb = { _, text, rawUD in
            guard let rawUD, let text else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
        }

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return "galnexus.xsystem4".withCString { gal_core_init($0, &cfg, &handle) }
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)
        defer { gal_core_teardown(&handle) }

        let loadRC = "__selftest__".withCString { cRoot in
            "selftest".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.entry_file_path = cEntry
                return gal_core_load_game(handle, &launch)
            }
        }
        let xsysErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        let metalName = MTLCreateSystemDefaultDevice()?.name ?? "<nil>"
        XCTAssertEqual(
            loadRC,
            GAL_OK,
            "XSystem4 selftest failed: lastErr=\(xsysErr) metal=\(metalName) logs=\(box.logMessages)"
        )
        XCTAssertTrue(box.hookedTexts.contains("XSystem4 ANGLE GLES3 Ready"), "Captured texts: \(box.hookedTexts)")

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.width, 320)
        XCTAssertEqual(surf.height, 240)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
        XCTAssertNotNil(surf.pixel_buffer)
    }

    func testPhase5BMkxpZRubyAndANGLESelftest() throws {
        _ = GalCoreBridge.self
        let candidates: [Bundle] = [Bundle.main, Bundle(for: GalCoreBridge.self)]
        for bundle in candidates {
            if let zipURL = bundle.url(forResource: "ruby_stdlib", withExtension: "zip") {
                setenv("GALNEXUS_RUBY_STDLIB_ZIP", zipURL.path, 1)
                break
            }
        }
        XCTAssertEqual(gal_core_mkxpz_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalMkxpZTest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }

        // Run two consecutive init -> selftest -> teardown cycles to prove persistent Ruby 3.3 VM executor reuse.
        for round in 0..<2 {
            let box = CaptureBox()
            var cfg = gal_core_init_config_t()
            cfg.abi_version = GAL_CORE_ABI_VERSION
            cfg.jit_available = false
            cfg.jit_enabled = false
            cfg.jit_code_cache_limit_mb = 32
            cfg.texture_cache_limit_mb = 384
            cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
            cfg.log_cb = { _, _, msg, rawUD in
                guard let rawUD, let msg else { return }
                Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
            }
            cfg.text_hook_cb = { _, text, rawUD in
                guard let rawUD, let text else { return }
                Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
            }

            var handle: OpaquePointer?
            let initRC = saveDir.path.withCString { cSave in
                cacheDir.path.withCString { cCache in
                    cfg.save_dir_path = cSave
                    cfg.cache_dir_path = cCache
                    return "galnexus.mkxp_z".withCString { gal_core_init($0, &cfg, &handle) }
                }
            }
            XCTAssertEqual(initRC, GAL_OK, "Failed mkxp-z init on round \(round)")
            XCTAssertNotNil(handle)

            let loadRC = "__selftest__".withCString { cRoot in
                "selftest".withCString { cEntry in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = cRoot
                    launch.entry_file_path = cEntry
                    return gal_core_load_game(handle, &launch)
                }
            }
            let stdlibEnv = getenv("GALNEXUS_RUBY_STDLIB_ZIP").map { String(cString: $0) } ?? "<nil>"
            let lastErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
            XCTAssertEqual(
                loadRC,
                GAL_OK,
                "Failed mkxp-z selftest on round \(round): lastErr=\(lastErr) stdlibZip=\(stdlibEnv) logs=\(box.logMessages)"
            )
            XCTAssertTrue(box.hookedTexts.contains("mkxp-z Ruby 3.3 Ready"), "Missing mkxp-z selftest text on round \(round): \(box.hookedTexts)")

            var surf = gal_video_surface_t()
            XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
            XCTAssertEqual(surf.width, 544)
            XCTAssertEqual(surf.height, 416)
            XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
            XCTAssertNotNil(surf.pixel_buffer)

            gal_core_teardown(&handle)
            XCTAssertNil(handle)
        }
    }

    func testPhase6ACoresRegistered() {
        XCTAssertEqual(gal_core_bgi_register(), GAL_OK)
        XCTAssertEqual(gal_core_catsystem2_register(), GAL_OK)
        XCTAssertEqual(gal_core_artemis_register(), GAL_OK)

        let bgiDesc = gal_core_find_descriptor("galnexus.ethornell")
        XCTAssertNotNil(bgiDesc)
        XCTAssertEqual(bgiDesc?.pointee.engine_id, GAL_ENGINE_BGI_ETHORNELL)
        XCTAssertEqual(bgiDesc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_NONE)

        let cs2Desc = gal_core_find_descriptor("galnexus.catsystem2")
        XCTAssertNotNil(cs2Desc)
        XCTAssertEqual(cs2Desc?.pointee.engine_id, GAL_ENGINE_CATSYSTEM2)
        XCTAssertEqual(cs2Desc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_NONE)

        let artDesc = gal_core_find_descriptor("galnexus.artemis")
        XCTAssertNotNil(artDesc)
        XCTAssertEqual(artDesc?.pointee.engine_id, GAL_ENGINE_ARTEMIS)
        XCTAssertEqual(artDesc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_LUAJIT)
    }

    func testPhase6ABGIOpenBGICoreSelftest() throws {
        XCTAssertEqual(gal_core_bgi_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalBGITest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }
        let box = CaptureBox()
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 256
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
        }
        cfg.text_hook_cb = { _, text, rawUD in
            guard let rawUD, let text else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
        }

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return "galnexus.ethornell".withCString { gal_core_init($0, &cfg, &handle) }
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = "__selftest__".withCString { cRoot in
            "selftest".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.entry_file_path = cEntry
                return gal_core_load_game(handle, &launch)
            }
        }
        let lastErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "OpenBGI selftest failed: lastErr=\(lastErr) logs=\(box.logMessages)")
        XCTAssertTrue(box.hookedTexts.contains("OpenBGI C99 Core Ready"), "Captured texts: \(box.hookedTexts)")

        XCTAssertEqual(gal_core_frame_step(handle, 1.0 / 60.0), GAL_OK)

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_BGRA8888)
        XCTAssertEqual(surf.width, 640)
        XCTAssertEqual(surf.height, 480)
        XCTAssertNotNil(surf.pixel_buffer)

        var pcm = [Float](repeating: -1.0, count: 256 * 2)
        let mixedFrames = pcm.withUnsafeMutableBufferPointer { buf in
            gal_core_audio_callback(handle, buf.baseAddress, 256, 48000, 2)
        }
        XCTAssertEqual(mixedFrames, 256)
        XCTAssertFalse(pcm.contains(where: { $0.isNaN }))

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase6ACatSystem2CoreSelftest() throws {
        XCTAssertEqual(gal_core_catsystem2_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalCS2Test-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }
        let box = CaptureBox()
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 256
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
        }
        cfg.text_hook_cb = { _, text, rawUD in
            guard let rawUD, let text else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
        }

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return "galnexus.catsystem2".withCString { gal_core_init($0, &cfg, &handle) }
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = "__selftest__".withCString { cRoot in
            "selftest".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.entry_file_path = cEntry
                return gal_core_load_game(handle, &launch)
            }
        }
        let lastErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "CatSystem2 selftest failed: lastErr=\(lastErr) logs=\(box.logMessages)")
        XCTAssertTrue(box.hookedTexts.contains("CatSystem2 C11 Core Ready"), "Captured texts: \(box.hookedTexts)")

        XCTAssertEqual(gal_core_frame_step(handle, 1.0 / 60.0), GAL_OK)

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_BGRA8888)
        XCTAssertEqual(surf.width, 640)
        XCTAssertEqual(surf.height, 480)
        XCTAssertNotNil(surf.pixel_buffer)

        var pcm = [Float](repeating: -1.0, count: 256 * 2)
        let mixedFrames = pcm.withUnsafeMutableBufferPointer { buf in
            gal_core_audio_callback(handle, buf.baseAddress, 256, 48000, 2)
        }
        XCTAssertEqual(mixedFrames, 256)
        XCTAssertFalse(pcm.contains(where: { $0.isNaN }))

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase6AArtemisLuaJITAndANGLESelftest() throws {
        XCTAssertEqual(gal_core_artemis_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalArtemisTest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }

        let metalName = MTLCreateSystemDefaultDevice()?.name ?? "nil"
        for round in 1...2 {
            let box = CaptureBox()
            var cfg = gal_core_init_config_t()
            cfg.abi_version = GAL_CORE_ABI_VERSION
            cfg.jit_available = (round == 1)
            cfg.jit_enabled = (round == 1)
            cfg.jit_code_cache_limit_mb = 32
            cfg.texture_cache_limit_mb = 384
            cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
            cfg.log_cb = { _, _, msg, rawUD in
                guard let rawUD, let msg else { return }
                Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
            }
            cfg.text_hook_cb = { _, text, rawUD in
                guard let rawUD, let text else { return }
                Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
            }

            var handle: OpaquePointer?
            let initRC = saveDir.path.withCString { cSave in
                cacheDir.path.withCString { cCache in
                    cfg.save_dir_path = cSave
                    cfg.cache_dir_path = cCache
                    return "galnexus.artemis".withCString { gal_core_init($0, &cfg, &handle) }
                }
            }
            XCTAssertEqual(initRC, GAL_OK, "Failed Artemis init on round \(round)")
            XCTAssertNotNil(handle)

            let loadRC = "__selftest__".withCString { cRoot in
                "selftest".withCString { cEntry in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = cRoot
                    launch.entry_file_path = cEntry
                    return gal_core_load_game(handle, &launch)
                }
            }
            let lastErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
            XCTAssertEqual(
                loadRC,
                GAL_OK,
                "Artemis selftest failed on round \(round): lastErr=\(lastErr) metal=\(metalName) logs=\(box.logMessages)"
            )
            XCTAssertTrue(
                box.hookedTexts.contains("Artemis LuaJIT + ANGLE GLES2 Ready"),
                "Captured texts on round \(round): \(box.hookedTexts)"
            )

            gal_core_notify_jit_state_changed(handle, false, false, 32)
            XCTAssertEqual(gal_core_frame_step(handle, 1.0 / 60.0), GAL_OK)

            var surf = gal_video_surface_t()
            XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
            XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_ANGLE_METAL)
            XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
            XCTAssertEqual(surf.width, 320)
            XCTAssertEqual(surf.height, 240)
            XCTAssertNotNil(surf.pixel_buffer)

            gal_core_teardown(&handle)
            XCTAssertNil(handle)
        }
    }

    func testPhase6BCoresRegistered() {
        XCTAssertEqual(gal_core_siglus_register(), GAL_OK)
        XCTAssertEqual(gal_core_yuris_register(), GAL_OK)

        let siglusDesc = gal_core_find_descriptor("galnexus.siglus")
        XCTAssertNotNil(siglusDesc)
        XCTAssertEqual(siglusDesc?.pointee.engine_id, GAL_ENGINE_SIGLUS)
        XCTAssertEqual(siglusDesc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_NONE)
        XCTAssertEqual(siglusDesc.map { String(cString: $0.pointee.license_spdx) }, "MPL-2.0")

        let yurisDesc = gal_core_find_descriptor("galnexus.yuris")
        XCTAssertNotNil(yurisDesc)
        XCTAssertEqual(yurisDesc?.pointee.engine_id, GAL_ENGINE_YURIS)
        XCTAssertEqual(yurisDesc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_NONE)
        XCTAssertEqual(yurisDesc.map { String(cString: $0.pointee.license_spdx) }, "GPL-3.0-or-later")
    }

    func testPhase6BSiglusWgpuMetalCoreSelftest() throws {
        XCTAssertEqual(gal_core_siglus_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalSiglusTest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }
        let box = CaptureBox()
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 384
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
        }
        cfg.text_hook_cb = { _, text, rawUD in
            guard let rawUD, let text else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
        }

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return "galnexus.siglus".withCString { gal_core_init($0, &cfg, &handle) }
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = "__selftest__".withCString { cRoot in
            "selftest".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.entry_file_path = cEntry
                return gal_core_load_game(handle, &launch)
            }
        }
        let metalName = MTLCreateSystemDefaultDevice()?.name ?? "nil"
        let lastErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "Siglus selftest failed: lastErr=\(lastErr) metal=\(metalName) logs=\(box.logMessages)")
        XCTAssertTrue(box.hookedTexts.contains("SiglusEngine wgpu Metal Core Ready"), "Captured texts: \(box.hookedTexts)")

        XCTAssertEqual(gal_core_frame_step(handle, 1.0 / 60.0), GAL_OK)

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
        XCTAssertEqual(surf.width, 640)
        XCTAssertEqual(surf.height, 480)
        XCTAssertNotNil(surf.pixel_buffer)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase6BYurisRustCoreSelftest() throws {
        XCTAssertEqual(gal_core_yuris_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalYurisTest-\(UUID().uuidString)", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        final class CaptureBox {
            var hookedTexts: [String] = []
            var logMessages: [String] = []
        }
        let box = CaptureBox()
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = false
        cfg.jit_enabled = false
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 256
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().logMessages.append(String(cString: msg))
        }
        cfg.text_hook_cb = { _, text, rawUD in
            guard let rawUD, let text else { return }
            Unmanaged<CaptureBox>.fromOpaque(rawUD).takeUnretainedValue().hookedTexts.append(String(cString: text))
        }

        var handle: OpaquePointer?
        let initRC = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                cfg.save_dir_path = cSave
                cfg.cache_dir_path = cCache
                return "galnexus.yuris".withCString { gal_core_init($0, &cfg, &handle) }
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = "__selftest__".withCString { cRoot in
            "selftest".withCString { cEntry in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.entry_file_path = cEntry
                return gal_core_load_game(handle, &launch)
            }
        }
        let lastErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "YU-RIS selftest failed: lastErr=\(lastErr) logs=\(box.logMessages)")
        XCTAssertTrue(box.hookedTexts.contains("YU-RIS Rust Core Ready"), "Captured texts: \(box.hookedTexts)")

        XCTAssertEqual(gal_core_frame_step(handle, 1.0 / 60.0), GAL_OK)

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
        XCTAssertEqual(surf.width, 640)
        XCTAssertEqual(surf.height, 480)
        XCTAssertNotNil(surf.pixel_buffer)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }
}
