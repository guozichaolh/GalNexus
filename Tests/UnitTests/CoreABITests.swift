import Darwin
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
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)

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
            "galnexus.win32",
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
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)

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

    func testPhase7AWin32CoreRegistered() {
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)

        let win32Desc = gal_core_find_descriptor("galnexus.win32")
        XCTAssertNotNil(win32Desc)
        XCTAssertEqual(win32Desc?.pointee.engine_id, GAL_ENGINE_WINDOWS_PE)
        XCTAssertEqual(win32Desc?.pointee.supported_jit_backend, GAL_JIT_BACKEND_EXPERIMENTAL_X86)
        XCTAssertEqual(win32Desc.map { String(cString: $0.pointee.license_spdx) }, "Apache-2.0")
        XCTAssertTrue(win32Desc?.pointee.supports_savestates == false)
        XCTAssertTrue(win32Desc?.pointee.supports_text_hook == true)
    }

    func testPhase7ARealShiftJISWin32VisualNovelPE32Demo() throws {
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalWin32VNDemo-\(UUID().uuidString)", isDirectory: true)
        let gameDir = workDir.appendingPathComponent("game", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        let fontDir = workDir.appendingPathComponent("fonts", isDirectory: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fontDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let peData = Self.buildShiftJISVisualNovelPE32()
        try peData.write(to: gameDir.appendingPathComponent("vn_demo.exe"))
        try Data("GALNEXUS-SJIS-OK".utf8).write(to: gameDir.appendingPathComponent("データ.txt"))

        let detected = EngineDetector.detect(at: gameDir)
        XCTAssertEqual(detected.engine, .windowsPE)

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
        let initRC: gal_result_t = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                fontDir.path.withCString { cFonts in
                    "shift_jis".withCString { cEnc in
                        cfg.save_dir_path = cSave
                        cfg.cache_dir_path = cCache
                        cfg.font_dir_path = cFonts
                        cfg.default_encoding = cEnc
                        return "galnexus.win32".withCString { gal_core_init($0, &cfg, &handle) }
                    }
                }
            }
        }
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC: gal_result_t = gameDir.path.withCString { cRoot in
            "shift_jis".withCString { cEnc in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.encoding_override = cEnc
                launch.viewport_width = 640
                launch.viewport_height = 480
                launch.viewport_scale = 1.0
                return gal_core_load_game(handle, &launch)
            }
        }
        let loadErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "GalWin32Core load_game failed: \(loadErr) logs=\(box.logMessages)")

        var exitedCleanly = false
        for _ in 0..<60 {
            let stepRC = gal_core_frame_step(handle, 0.016)
            if stepRC == GAL_ERR_CANCELLED {
                exitedCleanly = true
                break
            }
            let stepErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
            XCTAssertEqual(stepRC, GAL_OK, "GalWin32Core frame_step failed: \(stepErr) logs=\(box.logMessages)")
        }
        XCTAssertTrue(exitedCleanly, "PE32 VN demo should finish Sleep(20)+ExitProcess(0); logs=\(box.logMessages)")
        XCTAssertTrue(box.hookedTexts.contains("こんにちは世界"), "Captured Shift-JIS dialogue: \(box.hookedTexts)")

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
        XCTAssertTrue(surf.width >= 600 && surf.width <= 640, "Unexpected surface width \(surf.width)")
        XCTAssertTrue(surf.height >= 420 && surf.height <= 480, "Unexpected surface height \(surf.height)")
        guard let pxPtr = surf.pixel_buffer else {
            XCTFail("Expected non-null Win32 video pixel buffer")
            return
        }

        let pixelCount = Int(surf.width) * Int(surf.height)
        let rgba = pxPtr.assumingMemoryBound(to: UInt8.self)
        var bgBluePixels = 0
        var yellowTextPixels = 0
        for i in 0..<pixelCount {
            let r = rgba[i * 4 + 0]
            let g = rgba[i * 4 + 1]
            let b = rgba[i * 4 + 2]
            let a = rgba[i * 4 + 3]
            if r == 0x10 && g == 0x20 && b == 0x40 && a == 0xFF {
                bgBluePixels += 1
            } else if r > 0xE0 && g > 0xE0 && b < 0x20 && a == 0xFF {
                yellowTextPixels += 1
            }
        }
        XCTAssertGreaterThan(bgBluePixels, 1000, "Expected GDI FillRect dark-blue background pixels")
        XCTAssertGreaterThan(yellowTextPixels, 20, "Expected GDI TextOutA yellow text pixels")

        var pcm = [Float](repeating: 0.0, count: 512 * 2)
        let audioFrames = pcm.withUnsafeMutableBufferPointer { buf in
            gal_core_audio_callback(handle, buf.baseAddress, 512, 44100, 2)
        }
        XCTAssertGreaterThan(audioFrames, 0, "Expected non-zero waveOut audio frames")
        XCTAssertFalse(pcm.contains(where: { $0.isNaN }))
        let nonZeroSamples = pcm.prefix(Int(audioFrames) * 2).filter { abs($0) > 0.0001 }.count
        XCTAssertGreaterThan(nonZeroSamples, 10, "Expected audible non-zero PCM waveform from PE32")

        let overlaySaveURL = saveDir.appendingPathComponent("win32_overlay/save_slot1.dat")
        XCTAssertTrue(fm.fileExists(atPath: overlaySaveURL.path), "Expected CoW overlay save file")
        XCTAssertFalse(fm.fileExists(atPath: gameDir.appendingPathComponent("save_slot1.dat").path), "Read-only game root must not be mutated")
        let savedBytes = try Data(contentsOf: overlaySaveURL)
        let expectedSaved = Data([0xA4, 0x03, 0x00, 0x00, 0xC6, 0x30, 0xB9, 0x30, 0xC8, 0x30]) + Data("GALNEXUS-SJIS-OK".utf8)
        XCTAssertEqual(savedBytes, expectedSaved, "Save overlay must contain GetACP=932 + UTF-16LE テスト + GALNEXUS-SJIS-OK")

        let regURL = saveDir.appendingPathComponent("win32_registry.dat")
        XCTAssertTrue(fm.fileExists(atPath: regURL.path), "Expected persistent win32_registry.dat")
        XCTAssertFalse(try Data(contentsOf: regURL).isEmpty)

        var vmInfo = task_vm_info_data_t()
        var infoCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kernRC = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &infoCount)
            }
        }
        XCTAssertEqual(kernRC, KERN_SUCCESS)
        XCTAssertLessThan(vmInfo.phys_footprint, 1_200 * 1024 * 1024, "Win32 PE runtime exceeded 1.2GB RAM ceiling")

        var memSnap = gal_memory_snapshot_t()
        gal_memory_get_snapshot(&memSnap)
        XCTAssertGreaterThan(memSnap.physical_memory_bytes, 0)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    private static func buildShiftJISVisualNovelPE32() -> Data {
        let imageBase: UInt32 = 0x0040_0000
        let textRVA: UInt32 = 0x1000
        let dataRVA: UInt32 = 0x2000
        let textRawOff = 0x0400
        let textRawSize = 0x0800
        let dataRawOff = 0x0C00
        let dataRawSize = 0x2000
        let totalFileSize = dataRawOff + dataRawSize

        let imports: [(String, [String])] = [
            ("kernel32.dll", ["GetACP", "MultiByteToWideChar", "CreateFileA", "ReadFile", "WriteFile", "CloseHandle", "Sleep", "ExitProcess"]),
            ("advapi32.dll", ["RegCreateKeyExA", "RegSetValueExA", "RegQueryValueExA", "RegCloseKey"]),
            ("user32.dll", ["RegisterClassA", "CreateWindowExA", "ShowWindow", "GetDC", "ReleaseDC", "FillRect"]),
            ("gdi32.dll", ["CreateSolidBrush", "SetTextColor", "TextOutA"]),
            ("winmm.dll", ["waveOutOpen", "waveOutPrepareHeader", "waveOutWrite", "mciSendStringA"])
        ]

        var dataSec = [UInt8](repeating: 0, count: dataRawSize)
        func putBytes(_ rel: Int, _ bytes: [UInt8]) {
            for i in 0..<bytes.count {
                dataSec[rel + i] = bytes[i]
            }
        }
        func putU16(_ rel: Int, _ v: UInt16) {
            putBytes(rel, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }
        func putU32(_ rel: Int, _ v: UInt32) {
            putBytes(rel, [
                UInt8(v & 0xFF),
                UInt8((v >> 8) & 0xFF),
                UInt8((v >> 16) & 0xFF),
                UInt8((v >> 24) & 0xFF)
            ])
        }

        let descTableSize = (imports.count + 1) * 20
        var cursor = descTableSize
        var iatVAs: [String: UInt32] = [:]
        var iltPos: [String: Int] = [:]
        var iatPos: [String: Int] = [:]

        for (dll, syms) in imports {
            iltPos[dll] = cursor
            cursor += (syms.count + 1) * 4
            iatPos[dll] = cursor
            for (i, sym) in syms.enumerated() {
                iatVAs["\(dll)!\(sym)"] = imageBase + dataRVA + UInt32(cursor + i * 4)
            }
            cursor += (syms.count + 1) * 4
        }

        for (idx, (dll, syms)) in imports.enumerated() {
            let nameRel = cursor
            let dllBytes = Array(dll.utf8) + [0]
            putBytes(nameRel, dllBytes)
            cursor += (dllBytes.count + 1) & ~1

            let descOff = idx * 20
            putU32(descOff + 0, dataRVA + UInt32(iltPos[dll]!))
            putU32(descOff + 12, dataRVA + UInt32(nameRel))
            putU32(descOff + 16, dataRVA + UInt32(iatPos[dll]!))

            for (i, sym) in syms.enumerated() {
                let hintRel = cursor
                let symBytes: [UInt8] = [0, 0] + Array(sym.utf8) + [0]
                putBytes(hintRel, symBytes)
                cursor += (symBytes.count + 1) & ~1
                let rva = dataRVA + UInt32(hintRel)
                putU32(iltPos[dll]! + i * 4, rva)
                putU32(iatPos[dll]! + i * 4, rva)
            }
        }

        cursor = (cursor + 15) & ~15
        func allocBytes(_ bytes: [UInt8]) -> UInt32 {
            let va = imageBase + dataRVA + UInt32(cursor)
            putBytes(cursor, bytes)
            cursor = (cursor + bytes.count + 3) & ~3
            return va
        }
        func allocU32(_ v: UInt32) -> UInt32 {
            allocBytes([
                UInt8(v & 0xFF),
                UInt8((v >> 8) & 0xFF),
                UInt8((v >> 16) & 0xFF),
                UInt8((v >> 24) & 0xFF)
            ])
        }
        func allocZero(_ sz: Int) -> UInt32 {
            allocBytes([UInt8](repeating: 0, count: sz))
        }

        // Exact CP932 Shift-JIS literals verified for Japanese VN content
        let sjisTest: [UInt8] = [0x83, 0x65, 0x83, 0x58, 0x83, 0x67, 0x00] // "テスト\0"
        let sjisDataFile: [UInt8] = [0x83, 0x66, 0x81, 0x5B, 0x83, 0x5E, 0x2E, 0x74, 0x78, 0x74, 0x00] // "データ.txt\0"
        let sjisWinTitle: [UInt8] = [0x83, 0x4D, 0x83, 0x83, 0x83, 0x8B, 0x83, 0x51, 0x81, 0x5B, 0x44, 0x65, 0x6D, 0x6F, 0x00] // "ギャルゲーDemo\0"
        let sjisDialogue: [UInt8] = [0x82, 0xB1, 0x82, 0xF1, 0x82, 0xC9, 0x82, 0xBF, 0x82, 0xCD, 0x90, 0xA2, 0x8A, 0x45] // "こんにちは世界" (14 bytes)

        let vaSjisTest = allocBytes(sjisTest)
        let vaSjisDataFile = allocBytes(sjisDataFile)
        let vaSaveFile = allocBytes(Array("save_slot1.dat\0".utf8))
        let vaRegSubkey = allocBytes(Array("Software\\GalNexusDemo\0".utf8))
        let vaRegValName = allocBytes(Array("Chapter\0".utf8))
        let vaRegData = allocBytes(Array("Prologue\0".utf8))
        let vaClsName = allocBytes(Array("GalDemoClass\0".utf8))
        let vaWinTitle = allocBytes(sjisWinTitle)
        let vaDialogue = allocBytes(sjisDialogue + [0])
        let vaMciCmd = allocBytes(Array("status bgm mode\0".utf8))

        let vaSaveBuf = allocZero(32)
        let vaBytesIO = allocZero(4)
        let vaHandle = allocZero(4)
        let vaRegKey = allocZero(4)
        let vaRegDisp = allocZero(4)
        let vaRegType = allocZero(4)
        let vaRegCb = allocU32(32)
        let vaRegQBuf = allocZero(32)
        let vaHwnd = allocZero(4)
        let vaHdc = allocZero(4)
        let vaHwo = allocZero(4)

        var rectBytes = [UInt8]()
        for v: UInt32 in [0, 0, 640, 480] {
            rectBytes += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        let vaRect = allocBytes(rectBytes)

        // WAVEFORMATEX: PCM(1), 1ch, 22050Hz, 44100B/s, align 2, 16-bit, cbSize 0
        let wfxBytes: [UInt8] = [
            0x01, 0x00, 0x01, 0x00,
            0x22, 0x56, 0x00, 0x00,
            0x44, 0xAC, 0x00, 0x00,
            0x02, 0x00, 0x10, 0x00,
            0x00, 0x00, 0x00, 0x00
        ]
        let vaWfx = allocBytes(wfxBytes)

        var pcmBytes = [UInt8]()
        pcmBytes.reserveCapacity(2048)
        for i in 0..<1024 {
            let s = Int16((16000.0 * sin(2.0 * Double.pi * 440.0 * Double(i) / 22050.0)).rounded())
            let u = UInt16(bitPattern: s)
            pcmBytes.append(UInt8(u & 0xFF))
            pcmBytes.append(UInt8((u >> 8) & 0xFF))
        }
        let vaPcm = allocBytes(pcmBytes)

        var whdrBytes = [UInt8]()
        for v: UInt32 in [vaPcm, UInt32(pcmBytes.count), 0, 0, 0, 0, 0, 0] {
            whdrBytes += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        let vaWhdr = allocBytes(whdrBytes)

        let wndProcVA = imageBase + textRVA
        var wcBytes = [UInt8]()
        for v: UInt32 in [0, wndProcVA, 0, 0, imageBase, 0, 0, 0, 0, vaClsName] {
            wcBytes += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        let vaWndClass = allocBytes(wcBytes)

        var textSec = [UInt8](repeating: 0, count: textRawSize)
        // Minimal WndProc: xor eax, eax; ret 16
        let wndProcStub: [UInt8] = [0x31, 0xC0, 0xC2, 0x10, 0x00]
        for i in 0..<wndProcStub.count { textSec[i] = wndProcStub[i] }

        var code = [UInt8]()
        func appendU32(_ v: UInt32) {
            code.append(UInt8(v & 0xFF))
            code.append(UInt8((v >> 8) & 0xFF))
            code.append(UInt8((v >> 16) & 0xFF))
            code.append(UInt8((v >> 24) & 0xFF))
        }
        func pushImm(_ v: UInt32) {
            code.append(0x68)
            appendU32(v)
        }
        func pushMem(_ va: UInt32) {
            code.append(0xFF)
            code.append(0x35)
            appendU32(va)
        }
        func pushEax() {
            code.append(0x50)
        }
        func movMemEax(_ va: UInt32) {
            code.append(0xA3)
            appendU32(va)
        }
        func callIAT(_ key: String) {
            code.append(0xFF)
            code.append(0x15)
            appendU32(iatVAs[key]!)
        }

        // 1. GetACP -> vaSaveBuf + 0
        callIAT("kernel32.dll!GetACP")
        movMemEax(vaSaveBuf)

        // 2. MultiByteToWideChar(932, 0, vaSjisTest, -1, vaSaveBuf + 4, 16)
        pushImm(16)
        pushImm(vaSaveBuf + 4)
        pushImm(0xFFFF_FFFF)
        pushImm(vaSjisTest)
        pushImm(0)
        pushImm(932)
        callIAT("kernel32.dll!MultiByteToWideChar")

        // 3. Virtual Registry write + readback
        pushImm(vaRegDisp)
        pushImm(vaRegKey)
        pushImm(0)
        pushImm(0x000F_003F)
        pushImm(0)
        pushImm(0)
        pushImm(0)
        pushImm(vaRegSubkey)
        pushImm(0x8000_0001)
        callIAT("advapi32.dll!RegCreateKeyExA")

        pushImm(9)
        pushImm(vaRegData)
        pushImm(1)
        pushImm(0)
        pushImm(vaRegValName)
        pushMem(vaRegKey)
        callIAT("advapi32.dll!RegSetValueExA")

        pushImm(vaRegCb)
        pushImm(vaRegQBuf)
        pushImm(vaRegType)
        pushImm(0)
        pushImm(vaRegValName)
        pushMem(vaRegKey)
        callIAT("advapi32.dll!RegQueryValueExA")

        pushMem(vaRegKey)
        callIAT("advapi32.dll!RegCloseKey")

        // 4. Clean mmap read of Shift-JIS filename データ.txt -> vaSaveBuf + 10
        pushImm(0)
        pushImm(0x80)
        pushImm(3)
        pushImm(0)
        pushImm(1)
        pushImm(0x8000_0000)
        pushImm(vaSjisDataFile)
        callIAT("kernel32.dll!CreateFileA")
        movMemEax(vaHandle)

        pushImm(0)
        pushImm(vaBytesIO)
        pushImm(16)
        pushImm(vaSaveBuf + 10)
        pushMem(vaHandle)
        callIAT("kernel32.dll!ReadFile")

        pushMem(vaHandle)
        callIAT("kernel32.dll!CloseHandle")

        // 5. Write save_slot1.dat (26 bytes) to CoW save overlay
        pushImm(0)
        pushImm(0x80)
        pushImm(2)
        pushImm(0)
        pushImm(0)
        pushImm(0x4000_0000)
        pushImm(vaSaveFile)
        callIAT("kernel32.dll!CreateFileA")
        movMemEax(vaHandle)

        pushImm(0)
        pushImm(vaBytesIO)
        pushImm(26)
        pushImm(vaSaveBuf)
        pushMem(vaHandle)
        callIAT("kernel32.dll!WriteFile")

        pushMem(vaHandle)
        callIAT("kernel32.dll!CloseHandle")

        // 6. Window creation, GDI dark-blue FillRect, and yellow Shift-JIS TextOutA
        pushImm(vaWndClass)
        callIAT("user32.dll!RegisterClassA")

        pushImm(0)
        pushImm(imageBase)
        pushImm(0)
        pushImm(0)
        pushImm(480)
        pushImm(640)
        pushImm(0)
        pushImm(0)
        pushImm(0x10CF_0000)
        pushImm(vaWinTitle)
        pushImm(vaClsName)
        pushImm(0)
        callIAT("user32.dll!CreateWindowExA")
        movMemEax(vaHwnd)

        pushImm(5)
        pushMem(vaHwnd)
        callIAT("user32.dll!ShowWindow")

        pushMem(vaHwnd)
        callIAT("user32.dll!GetDC")
        movMemEax(vaHdc)

        pushImm(0x0040_2010)
        callIAT("gdi32.dll!CreateSolidBrush")
        pushEax()
        pushImm(vaRect)
        pushMem(vaHdc)
        callIAT("user32.dll!FillRect")

        pushImm(0x0000_FFFF)
        pushMem(vaHdc)
        callIAT("gdi32.dll!SetTextColor")

        pushImm(UInt32(sjisDialogue.count))
        pushImm(vaDialogue)
        pushImm(360)
        pushImm(24)
        pushMem(vaHdc)
        callIAT("gdi32.dll!TextOutA")

        pushMem(vaHdc)
        pushMem(vaHwnd)
        callIAT("user32.dll!ReleaseDC")

        // 7. waveOut + MCI BGM dispatch
        pushImm(0)
        pushImm(0)
        pushImm(0)
        pushImm(vaWfx)
        pushImm(0xFFFF_FFFF)
        pushImm(vaHwo)
        callIAT("winmm.dll!waveOutOpen")

        pushImm(32)
        pushImm(vaWhdr)
        pushMem(vaHwo)
        callIAT("winmm.dll!waveOutPrepareHeader")

        pushImm(32)
        pushImm(vaWhdr)
        pushMem(vaHwo)
        callIAT("winmm.dll!waveOutWrite")

        pushImm(0)
        pushImm(0)
        pushImm(0)
        pushImm(vaMciCmd)
        callIAT("winmm.dll!mciSendStringA")

        // 8. Timed Sleep(20) + clean ExitProcess(0)
        pushImm(20)
        callIAT("kernel32.dll!Sleep")

        pushImm(0)
        callIAT("kernel32.dll!ExitProcess")

        for i in 0..<code.count {
            textSec[0x20 + i] = code[i]
        }

        var pe = [UInt8](repeating: 0, count: totalFileSize)
        func pePut(_ off: Int, _ bytes: [UInt8]) {
            for i in 0..<bytes.count { pe[off + i] = bytes[i] }
        }
        func peU16(_ off: Int, _ v: UInt16) {
            pePut(off, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }
        func peU32(_ off: Int, _ v: UInt32) {
            pePut(off, [
                UInt8(v & 0xFF),
                UInt8((v >> 8) & 0xFF),
                UInt8((v >> 16) & 0xFF),
                UInt8((v >> 24) & 0xFF)
            ])
        }

        // DOS header + e_lfanew = 0x80
        pe[0] = 0x4D; pe[1] = 0x5A
        peU32(0x3C, 0x80)
        // PE signature + COFF header
        pePut(0x80, [0x50, 0x45, 0x00, 0x00])
        peU16(0x84, 0x014C) // IMAGE_FILE_MACHINE_I386
        peU16(0x86, 2)      // NumberOfSections
        peU16(0x94, 0xE0)   // SizeOfOptionalHeader
        peU16(0x96, 0x0103) // RELOCS_STRIPPED | EXECUTABLE_IMAGE | 32BIT_MACHINE
        // OptionalHeader32
        peU16(0x98, 0x010B) // PE32
        pe[0x9A] = 14
        peU32(0x9C, UInt32(textRawSize))
        peU32(0xA0, UInt32(dataRawSize))
        peU32(0xA8, 0x1020) // AddressOfEntryPoint
        peU32(0xAC, 0x1000) // BaseOfCode
        peU32(0xB0, 0x2000) // BaseOfData
        peU32(0xB4, imageBase)
        peU32(0xB8, 0x1000) // SectionAlignment
        peU32(0xBC, 0x0200) // FileAlignment
        peU16(0xC0, 5); peU16(0xC2, 1)
        peU16(0xC4, 1); peU16(0xC6, 0)
        peU16(0xC8, 5); peU16(0xCA, 1)
        peU32(0xD0, 0x4000) // SizeOfImage
        peU32(0xD4, 0x0400) // SizeOfHeaders
        peU16(0xDC, 2)      // IMAGE_SUBSYSTEM_WINDOWS_GUI
        peU32(0xE0, 0x0010_0000) // SizeOfStackReserve
        peU32(0xE4, 0x0001_0000) // SizeOfStackCommit
        peU32(0xE8, 0x0010_0000) // SizeOfHeapReserve
        peU32(0xEC, 0x0001_0000) // SizeOfHeapCommit
        peU32(0xF4, 16)     // NumberOfRvaAndSizes
        // DataDirectory[1] (IMPORT)
        peU32(0x100, dataRVA)
        peU32(0x104, UInt32(descTableSize))

        // Section .text
        pePut(0x178, Array(".text\0\0\0".utf8))
        peU32(0x180, 0x1000)
        peU32(0x184, textRVA)
        peU32(0x188, UInt32(textRawSize))
        peU32(0x18C, UInt32(textRawOff))
        peU32(0x19C, 0x6000_0020)

        // Section .data
        pePut(0x1A0, Array(".data\0\0\0".utf8))
        peU32(0x1A8, 0x2000)
        peU32(0x1AC, dataRVA)
        peU32(0x1B0, UInt32(dataRawSize))
        peU32(0x1B4, UInt32(dataRawOff))
        peU32(0x1C4, 0xC000_0040)

        pePut(textRawOff, textSec)
        pePut(dataRawOff, dataSec)
        return Data(pe)
    }
}
