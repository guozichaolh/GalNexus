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
private let persistentUnitTestVTablePtr: UnsafeMutablePointer<gal_core_vtable_t> = {
    let ptr = UnsafeMutablePointer<gal_core_vtable_t>.allocate(capacity: 1)
    ptr.initialize(to: gal_core_vtable_t())
    return ptr
}()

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
        persistentUnitTestVTablePtr.pointee = gal_core_vtable_t()
        persistentUnitTestVTablePtr.pointee.abi_version = GAL_CORE_ABI_VERSION
        persistentUnitTestVTablePtr.pointee.descriptor = gal_core_descriptor_t(
            core_id: testCoreID,
            display_name: testCoreName,
            version: testCoreVer,
            license_spdx: testCoreLic,
            engine_id: GAL_ENGINE_VNDS,
            supported_jit_backend: GAL_JIT_BACKEND_NONE,
            supports_savestates: true,
            supports_text_hook: false
        )
        persistentUnitTestVTablePtr.pointee.`init` = testCoreInit
        persistentUnitTestVTablePtr.pointee.load_game = testCoreLoadGame
        persistentUnitTestVTablePtr.pointee.frame_step = testCoreFrameStep
        persistentUnitTestVTablePtr.pointee.teardown = testCoreTeardown

        XCTAssertEqual(gal_core_register_vtable(UnsafePointer(persistentUnitTestVTablePtr)), GAL_OK)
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
        XCTAssertEqual(gal_core_droid_register(), GAL_OK)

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
            "galnexus.droid",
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

    func testPhase7BBlinkJITAndNonJITFallbackConsistency() throws {
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)

        let (peData, expectedHash) = Self.buildBlinkChecksumAndShell32PE32()

        func runMode(jitAvailable: Bool, jitEnabled: Bool) throws -> (Data, [String]) {
            let fm = FileManager.default
            let workDir = fm.temporaryDirectory.appendingPathComponent("GalBlinkMode-\(UUID().uuidString)", isDirectory: true)
            let gameDir = workDir.appendingPathComponent("game", isDirectory: true)
            let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
            let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
            let fontDir = workDir.appendingPathComponent("fonts", isDirectory: true)
            try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: fontDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: workDir) }

            try peData.write(to: gameDir.appendingPathComponent("blink_bench.exe"))

            final class LogBox {
                var logs: [String] = []
            }
            let box = LogBox()
            var cfg = gal_core_init_config_t()
            cfg.abi_version = GAL_CORE_ABI_VERSION
            cfg.jit_available = jitAvailable
            cfg.jit_enabled = jitEnabled
            cfg.jit_code_cache_limit_mb = 32
            cfg.texture_cache_limit_mb = 384
            cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
            cfg.log_cb = { _, _, msg, rawUD in
                guard let rawUD, let msg else { return }
                Unmanaged<LogBox>.fromOpaque(rawUD).takeUnretainedValue().logs.append(String(cString: msg))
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
            defer {
                if handle != nil {
                    gal_core_teardown(&handle)
                }
            }

            let loadRC: gal_result_t = gameDir.path.withCString { cRoot in
                "shift_jis".withCString { cEnc in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = cRoot
                    launch.encoding_override = cEnc
                    launch.viewport_width = 320
                    launch.viewport_height = 240
                    launch.viewport_scale = 1.0
                    return gal_core_load_game(handle, &launch)
                }
            }
            XCTAssertEqual(loadRC, GAL_OK, "Blink load failed: \(box.logs)")

            var exited = false
            for _ in 0..<80 {
                let rc = gal_core_frame_step(handle, 0.016)
                if rc == GAL_ERR_CANCELLED {
                    exited = true
                    break
                }
                XCTAssertEqual(rc, GAL_OK, "Blink step failed: \(box.logs)")
            }
            XCTAssertTrue(exited, "PE32 did not complete cleanly (jit=\(jitEnabled)); logs=\(box.logs)")

            let outURL = saveDir.appendingPathComponent("win32_overlay/blink_out.dat")
            XCTAssertTrue(fm.fileExists(atPath: outURL.path))
            let data = try Data(contentsOf: outURL)
            gal_core_teardown(&handle)
            XCTAssertNil(handle)
            return (data, box.logs)
        }

        let (jitData, jitLogs) = try runMode(jitAvailable: true, jitEnabled: true)
        let (nojitData, nojitLogs) = try runMode(jitAvailable: false, jitEnabled: false)

        XCTAssertEqual(jitData, nojitData, "JIT and non-JIT fallback must produce identical guest output")
        XCTAssertGreaterThanOrEqual(jitData.count, 44)
        let gotHash = UInt32(jitData[0])
            | (UInt32(jitData[1]) << 8)
            | (UInt32(jitData[2]) << 16)
            | (UInt32(jitData[3]) << 24)
        XCTAssertEqual(gotHash, expectedHash)
        let tebFlag = UInt32(jitData[4])
            | (UInt32(jitData[5]) << 8)
            | (UInt32(jitData[6]) << 16)
            | (UInt32(jitData[7]) << 24)
        XCTAssertEqual(tebFlag, 1, "Expected non-null fs:[0x18] TEB pointer inside Blink guest")

        let pathStr = String(bytes: jitData[8..<44], encoding: .ascii) ?? ""
        XCTAssertTrue(pathStr.hasPrefix("C:\\Users\\GalNexus\\AppData\\Roaming"), "Unexpected SHGetFolderPathA output: \(pathStr)")
        XCTAssertTrue(jitLogs.contains(where: { $0.contains("BlinkJIT=true") }), "Expected BlinkJIT=true log: \(jitLogs)")
        XCTAssertTrue(nojitLogs.contains(where: { $0.contains("BlinkJIT=false") && $0.contains("RingMB=0") }), "Expected non-JIT log: \(nojitLogs)")
    }

    func testPhase7BWin32D3D9AngleMetalRendering() throws {
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalWin32D3D9-\(UUID().uuidString)", isDirectory: true)
        let gameDir = workDir.appendingPathComponent("game", isDirectory: true)
        let saveDir = workDir.appendingPathComponent("saves", isDirectory: true)
        let cacheDir = workDir.appendingPathComponent("cache", isDirectory: true)
        let fontDir = workDir.appendingPathComponent("fonts", isDirectory: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fontDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        try Self.buildD3D9QuadTestPE32().write(to: gameDir.appendingPathComponent("d3d9_demo.exe"))

        final class LogBox {
            var logs: [String] = []
        }
        let box = LogBox()
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = true
        cfg.jit_enabled = true
        cfg.jit_code_cache_limit_mb = 32
        cfg.texture_cache_limit_mb = 384
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { _, _, msg, rawUD in
            guard let rawUD, let msg else { return }
            Unmanaged<LogBox>.fromOpaque(rawUD).takeUnretainedValue().logs.append(String(cString: msg))
        }

        var handle: OpaquePointer?
        let initRC: gal_result_t = saveDir.path.withCString { cSave in
            cacheDir.path.withCString { cCache in
                fontDir.path.withCString { cFonts in
                    "utf-8".withCString { cEnc in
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
        defer {
            if handle != nil {
                gal_core_teardown(&handle)
            }
        }

        let loadRC: gal_result_t = gameDir.path.withCString { cRoot in
            "utf-8".withCString { cEnc in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = cRoot
                launch.encoding_override = cEnc
                launch.viewport_width = 128
                launch.viewport_height = 128
                launch.viewport_scale = 1.0
                return gal_core_load_game(handle, &launch)
            }
        }
        XCTAssertEqual(loadRC, GAL_OK, "D3D9 load failed: \(box.logs)")

        var exited = false
        for _ in 0..<80 {
            let rc = gal_core_frame_step(handle, 0.016)
            if rc == GAL_ERR_CANCELLED {
                exited = true
                break
            }
            XCTAssertEqual(rc, GAL_OK, "D3D9 step failed: \(box.logs)")
        }
        XCTAssertTrue(exited, "D3D9 test PE should exit cleanly; logs=\(box.logs)")
        XCTAssertTrue(box.logs.contains(where: { $0.contains("Win32 D3D device created (128x128") }), "Expected D3D device creation log: \(box.logs)")

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.width, 128)
        XCTAssertEqual(surf.height, 128)
        guard let pxPtr = surf.pixel_buffer else {
            XCTFail("Expected non-null D3D9 pixel buffer")
            return
        }
        let rgba = pxPtr.assumingMemoryBound(to: UInt8.self)
        // Corner (4, 4) should retain Clear color 0xFF103060 => (0x10, 0x30, 0x60)
        let bgOff = (4 * 128 + 4) * 4
        XCTAssertLessThanOrEqual(abs(Int(rgba[bgOff + 0]) - 0x10), 4)
        XCTAssertLessThanOrEqual(abs(Int(rgba[bgOff + 1]) - 0x30), 4)
        XCTAssertLessThanOrEqual(abs(Int(rgba[bgOff + 2]) - 0x60), 4)
        XCTAssertEqual(rgba[bgOff + 3], 0xFF)

        // Textured quad center (64, 64) should reflect texture 0xFF20E060 => (0x20, 0xE0, 0x60)
        let fgOff = (64 * 128 + 64) * 4
        XCTAssertLessThanOrEqual(abs(Int(rgba[fgOff + 0]) - 0x20), 6)
        XCTAssertLessThanOrEqual(abs(Int(rgba[fgOff + 1]) - 0xE0), 6)
        XCTAssertLessThanOrEqual(abs(Int(rgba[fgOff + 2]) - 0x60), 6)
        XCTAssertEqual(rgba[fgOff + 3], 0xFF)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase7BKiriKiriColdDLLPluginBridge() throws {
        XCTAssertEqual(gal_core_win32_register(), GAL_OK)
        XCTAssertEqual(gal_core_kirikiri_register(), GAL_OK)

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("GalKrkrColdDLL-\(UUID().uuidString)", isDirectory: true)
        let pluginDir = workDir.appendingPathComponent("plugin", isDirectory: true)
        try fm.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        defer {
            gal_win32_reset_krkr_plugins()
            try? fm.removeItem(at: workDir)
        }

        let dllURL = pluginDir.appendingPathComponent("cold_xp3_plug.dll")
        try Self.buildKiriKiriColdPluginDLL().write(to: dllURL)

        var res = gal_win32_krkr_plugin_result_t()
        let ok = workDir.path.withCString { cRoot in
            dllURL.path.withCString { cDll in
                "cold_xp3_plug".withCString { cName in
                    gal_win32_try_load_krkr_plugin(cRoot, cDll, cName, &res)
                }
            }
        }
        let diag = withUnsafePointer(to: res.diagnostic) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: res.diagnostic)) {
                String(cString: $0)
            }
        }
        XCTAssertTrue(ok, "Cold KiriKiri DLL bridge failed: \(diag)")
        XCTAssertTrue(res.loaded)
        XCTAssertTrue(res.v2link_succeeded)
        XCTAssertEqual(res.v2link_hr, 0)
        XCTAssertGreaterThanOrEqual(res.export_count, 1)
        XCTAssertGreaterThanOrEqual(res.queries_handled, 1)

        gal_win32_reset_krkr_plugins()
    }

    private struct SyntheticPE32Layout {
        let imageBase: UInt32
        let textRVA: UInt32
        let dataRVA: UInt32
        var dataSec: [UInt8]
        var cursor: Int
        let iatVAs: [String: UInt32]
        var relocRVAs: [UInt32] = []

        mutating func addReloc(_ rva: UInt32) {
            relocRVAs.append(rva)
        }

        mutating func allocBytes(_ bytes: [UInt8]) -> UInt32 {
            cursor = (cursor + 3) & ~3
            let rel = cursor
            for i in 0..<bytes.count { dataSec[rel + i] = bytes[i] }
            cursor += bytes.count
            return imageBase + dataRVA + UInt32(rel)
        }

        mutating func allocZeros(_ size: Int) -> UInt32 {
            cursor = (cursor + 3) & ~3
            let rel = cursor
            cursor += size
            return imageBase + dataRVA + UInt32(rel)
        }
    }

    private static func assembleSyntheticPE32(
        isDLL: Bool = false,
        imports: [(String, [String])],
        exports: [(String, UInt32)] = [],
        builder: (_ layout: inout SyntheticPE32Layout, _ iatVAs: [String: UInt32]) -> [UInt8]
    ) -> Data {
        let imageBase: UInt32 = 0x0040_0000
        let textRVA: UInt32 = 0x1000
        let dataRVA: UInt32 = 0x2000
        let textRawOff = 0x0400
        let textRawSize = 0x0800
        let dataRawOff = 0x0C00
        let dataRawSize = 0x2000
        let totalFileSize = dataRawOff + dataRawSize

        var dataSec = [UInt8](repeating: 0, count: dataRawSize)
        func putBytes(_ rel: Int, _ bytes: [UInt8]) {
            for i in 0..<bytes.count { dataSec[rel + i] = bytes[i] }
        }
        func putU16(_ rel: Int, _ v: UInt16) {
            putBytes(rel, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }
        func putU32(_ rel: Int, _ v: UInt32) {
            putBytes(rel, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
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
            let descRel = idx * 20
            let iltRel = iltPos[dll]!
            let iatRel = iatPos[dll]!
            for (si, sym) in syms.enumerated() {
                cursor = (cursor + 1) & ~1
                let hintNameRVA = dataRVA + UInt32(cursor)
                putU16(cursor, 0)
                putBytes(cursor + 2, Array(sym.utf8) + [0])
                cursor += 2 + sym.utf8.count + 1
                putU32(iltRel + si * 4, hintNameRVA)
                putU32(iatRel + si * 4, hintNameRVA)
            }
            let dllNameRVA = dataRVA + UInt32(cursor)
            putBytes(cursor, Array(dll.utf8) + [0])
            cursor += dll.utf8.count + 1
            putU32(descRel + 0, dataRVA + UInt32(iltRel))
            putU32(descRel + 12, dllNameRVA)
            putU32(descRel + 16, dataRVA + UInt32(iatRel))
        }

        var exportDirRVA: UInt32 = 0
        var exportDirSize: UInt32 = 0
        if !exports.isEmpty {
            cursor = (cursor + 3) & ~3
            let expStartRel = cursor
            exportDirRVA = dataRVA + UInt32(expStartRel)
            let dirSize = 40
            let fnsRel = expStartRel + dirSize
            let namesRel = fnsRel + exports.count * 4
            let ordsRel = namesRel + exports.count * 4
            var strCursor = (ordsRel + exports.count * 2 + 3) & ~3
            let modNameRVA = dataRVA + UInt32(strCursor)
            let modBytes = Array("cold_plug.dll".utf8) + [0]
            putBytes(strCursor, modBytes)
            strCursor += modBytes.count

            putU32(expStartRel + 12, modNameRVA)
            putU32(expStartRel + 16, 1) // Base
            putU32(expStartRel + 20, UInt32(exports.count))
            putU32(expStartRel + 24, UInt32(exports.count))
            putU32(expStartRel + 28, dataRVA + UInt32(fnsRel))
            putU32(expStartRel + 32, dataRVA + UInt32(namesRel))
            putU32(expStartRel + 36, dataRVA + UInt32(ordsRel))

            for (i, (ename, textOff)) in exports.enumerated() {
                putU32(fnsRel + i * 4, textRVA + textOff)
                let nameRVA = dataRVA + UInt32(strCursor)
                let eb = Array(ename.utf8) + [0]
                putBytes(strCursor, eb)
                strCursor += eb.count
                putU32(namesRel + i * 4, nameRVA)
                putU16(ordsRel + i * 2, UInt16(i))
            }
            exportDirSize = UInt32(strCursor - expStartRel)
            cursor = (strCursor + 15) & ~15
        } else {
            cursor = (cursor + 15) & ~15
        }

        var layout = SyntheticPE32Layout(
            imageBase: imageBase,
            textRVA: textRVA,
            dataRVA: dataRVA,
            dataSec: dataSec,
            cursor: cursor,
            iatVAs: iatVAs
        )
        let codeBytes = builder(&layout, iatVAs)
        var textSec = [UInt8](repeating: 0, count: textRawSize)
        for i in 0..<min(codeBytes.count, textRawSize) { textSec[i] = codeBytes[i] }

        var relocDirRVA: UInt32 = 0
        var relocDirSize: UInt32 = 0
        if !layout.relocRVAs.isEmpty {
            func relocPutU16(_ off: Int, _ v: UInt16) {
                layout.dataSec[off] = UInt8(v & 0xFF)
                layout.dataSec[off + 1] = UInt8((v >> 8) & 0xFF)
            }
            func relocPutU32(_ off: Int, _ v: UInt32) {
                layout.dataSec[off] = UInt8(v & 0xFF)
                layout.dataSec[off + 1] = UInt8((v >> 8) & 0xFF)
                layout.dataSec[off + 2] = UInt8((v >> 16) & 0xFF)
                layout.dataSec[off + 3] = UInt8((v >> 24) & 0xFF)
            }
            var grouped: [UInt32: [UInt32]] = [:]
            for rva in layout.relocRVAs {
                grouped[rva & ~UInt32(0x0FFF), default: []].append(rva)
            }
            var rc = (layout.cursor + 3) & ~3
            let relocStart = rc
            for pageRVA in grouped.keys.sorted() {
                let entries = grouped[pageRVA]!.sorted()
                let paddedCount = (entries.count + 1) & ~1
                let blockSize = 8 + paddedCount * 2
                precondition(rc + blockSize <= dataRawSize, "Synthetic PE .data overflow")
                relocPutU32(rc, pageRVA)
                relocPutU32(rc + 4, UInt32(blockSize))
                for (i, rva) in entries.enumerated() {
                    relocPutU16(rc + 8 + i * 2, UInt16(0x3000 | (rva & 0x0FFF)))
                }
                if paddedCount > entries.count {
                    relocPutU16(rc + 8 + entries.count * 2, 0)
                }
                rc += blockSize
            }
            relocDirRVA = dataRVA + UInt32(relocStart)
            relocDirSize = UInt32(rc - relocStart)
            layout.cursor = rc
        }

        var pe = [UInt8](repeating: 0, count: totalFileSize)
        func pePut(_ off: Int, _ bytes: [UInt8]) {
            for i in 0..<bytes.count { pe[off + i] = bytes[i] }
        }
        func pePut16(_ off: Int, _ v: UInt16) {
            pePut(off, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
        }
        func pePut32(_ off: Int, _ v: UInt32) {
            pePut(off, [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)])
        }

        pePut(0x00, [0x4D, 0x5A])
        pePut32(0x3C, 0x80)
        pePut(0x80, [0x50, 0x45, 0x00, 0x00])
        let coff = 0x84
        pePut16(coff + 0, 0x014C)
        pePut16(coff + 2, 2)
        pePut16(coff + 16, 0x00E0)
        pePut16(coff + 18, isDLL ? 0x2102 : 0x0102)

        let opt = coff + 20
        pePut16(opt + 0, 0x010B)
        pePut32(opt + 4, UInt32(textRawSize))
        pePut32(opt + 8, UInt32(dataRawSize))
        pePut32(opt + 16, textRVA)
        pePut32(opt + 20, textRVA)
        pePut32(opt + 24, dataRVA)
        pePut32(opt + 28, imageBase)
        pePut32(opt + 32, 0x1000)
        pePut32(opt + 36, 0x0200)
        pePut16(opt + 40, 4)
        pePut16(opt + 48, 4)
        pePut32(opt + 56, dataRVA + UInt32(dataRawSize))
        pePut32(opt + 60, 0x0400)
        pePut16(opt + 68, 2)
        pePut32(opt + 72, 0x0010_0000)
        pePut32(opt + 76, 0x1000)
        pePut32(opt + 80, 0x0010_0000)
        pePut32(opt + 84, 0x1000)
        pePut32(opt + 92, 16)
        if exportDirRVA != 0 {
            pePut32(opt + 96, exportDirRVA)
            pePut32(opt + 100, exportDirSize)
        }
        pePut32(opt + 104, dataRVA)
        pePut32(opt + 108, UInt32(descTableSize))
        if relocDirRVA != 0 {
            pePut32(opt + 136, relocDirRVA)
            pePut32(opt + 140, relocDirSize)
        }

        let secOff = opt + 0xE0
        pePut(secOff + 0, Array(".text\0\0\0".utf8))
        pePut32(secOff + 8, UInt32(textRawSize))
        pePut32(secOff + 12, textRVA)
        pePut32(secOff + 16, UInt32(textRawSize))
        pePut32(secOff + 20, UInt32(textRawOff))
        pePut32(secOff + 36, 0x6000_0020)

        let dSecOff = secOff + 40
        pePut(dSecOff + 0, Array(".data\0\0\0".utf8))
        pePut32(dSecOff + 8, UInt32(dataRawSize))
        pePut32(dSecOff + 12, dataRVA)
        pePut32(dSecOff + 16, UInt32(dataRawSize))
        pePut32(dSecOff + 20, UInt32(dataRawOff))
        pePut32(dSecOff + 36, 0xC000_0040)

        pePut(textRawOff, textSec)
        pePut(dataRawOff, layout.dataSec)
        return Data(pe)
    }

    private static func buildBlinkChecksumAndShell32PE32() -> (Data, UInt32) {
        var refHash: UInt32 = 0
        for c in stride(from: UInt32(50_000), through: 1, by: -1) {
            refHash = refHash &* 33
            refHash ^= c
            refHash = refHash &+ 0x9E37_79B9
        }
        let imports: [(String, [String])] = [
            ("kernel32.dll", ["CreateFileA", "WriteFile", "CloseHandle", "ExitProcess"]),
            ("shell32.dll", ["SHGetFolderPathA"])
        ]
        let pe = assembleSyntheticPE32(imports: imports) { layout, iat in
            let vaOutBuf = layout.allocZeros(64)
            let vaOutFile = layout.allocBytes(Array("blink_out.dat".utf8) + [0])
            let vaHandle = layout.allocZeros(4)
            let vaWritten = layout.allocZeros(4)

            var c = [UInt8]()
            func u32(_ v: UInt32) { c += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
            func pushI(_ v: UInt32) { c.append(0x68); u32(v) }
            func pushM(_ v: UInt32) { c += [0xFF, 0x35]; u32(v) }
            func callIAT(_ k: String) { c += [0xFF, 0x15]; u32(iat[k]!) }

            // 50,000-iteration x86 loop exercised inside Blink JIT / non-JIT fallback
            c += [0x31, 0xC0] // xor eax, eax
            c += [0xB9]; u32(50_000) // mov ecx, 50000
            let loopTop = c.count
            c += [0x6B, 0xC0, 33] // imul eax, eax, 33
            c += [0x31, 0xC8] // xor eax, ecx
            c += [0x05]; u32(0x9E37_79B9) // add eax, 0x9E3779B9
            c += [0x49] // dec ecx
            let rel8 = Int8(loopTop - (c.count + 2))
            c += [0x75, UInt8(bitPattern: rel8)] // jnz loopTop
            c.append(0xA3); u32(vaOutBuf)

            // Read TEB self pointer via fs:[0x18]
            c += [0x64, 0xA1, 0x18, 0x00, 0x00, 0x00] // mov eax, fs:[0x18]
            c += [0x85, 0xC0] // test eax, eax
            c += [0x0F, 0x95, 0xC2] // setnz dl
            c += [0x0F, 0xB6, 0xD2] // movzx edx, dl
            c += [0x89, 0x15]; u32(vaOutBuf + 4)

            // SHGetFolderPathA(NULL, CSIDL_APPDATA=0x1A, NULL, 0, vaOutBuf + 8)
            pushI(vaOutBuf + 8); pushI(0); pushI(0); pushI(0x1A); pushI(0)
            callIAT("shell32.dll!SHGetFolderPathA")

            // CreateFileA("blink_out.dat", GENERIC_WRITE, 0, 0, CREATE_ALWAYS, 0x80, 0)
            pushI(0); pushI(0x80); pushI(2); pushI(0); pushI(0); pushI(0x4000_0000); pushI(vaOutFile)
            callIAT("kernel32.dll!CreateFileA")
            c.append(0xA3); u32(vaHandle)

            pushI(0); pushI(vaWritten); pushI(44); pushI(vaOutBuf); pushM(vaHandle)
            callIAT("kernel32.dll!WriteFile")
            pushM(vaHandle)
            callIAT("kernel32.dll!CloseHandle")
            pushI(0)
            callIAT("kernel32.dll!ExitProcess")
            return c
        }
        return (pe, refHash)
    }

    private static func buildD3D9QuadTestPE32() -> Data {
        let imports: [(String, [String])] = [
            ("kernel32.dll", ["ExitProcess"]),
            ("d3d9.dll", ["Direct3DCreate9"])
        ]
        return assembleSyntheticPE32(imports: imports) { layout, iat in
            func u32Bytes(_ v: UInt32) -> [UInt8] {
                [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
            }
            var pp = [UInt8]()
            pp += u32Bytes(128) // BackBufferWidth
            pp += u32Bytes(128) // BackBufferHeight
            pp += u32Bytes(21)  // D3DFMT_A8R8G8B8
            pp += u32Bytes(1)
            pp += [UInt8](repeating: 0, count: 44)
            let vaPP = layout.allocBytes(pp)
            let vaDev = layout.allocZeros(4)
            let vaTex = layout.allocZeros(4)
            let vaLocked = layout.allocZeros(8)

            // 4 vertices x 28 bytes (FVF = 0x144: XYZRHW | DIFFUSE | TEX1)
            let quadCoords: [(Float, Float, Float, Float)] = [
                (16.0, 16.0, 0.0, 0.0),
                (112.0, 16.0, 1.0, 0.0),
                (112.0, 112.0, 1.0, 1.0),
                (16.0, 112.0, 0.0, 1.0)
            ]
            var vbytes = [UInt8]()
            for (x, y, u, v) in quadCoords {
                vbytes += u32Bytes(x.bitPattern)
                vbytes += u32Bytes(y.bitPattern)
                vbytes += u32Bytes(Float(0.0).bitPattern)
                vbytes += u32Bytes(Float(1.0).bitPattern)
                vbytes += u32Bytes(0xFFFF_FFFF)
                vbytes += u32Bytes(u.bitPattern)
                vbytes += u32Bytes(v.bitPattern)
            }
            let vaQuad = layout.allocBytes(vbytes)

            var c = [UInt8]()
            func u32(_ v: UInt32) { c += u32Bytes(v) }
            func pushI(_ v: UInt32) { c.append(0x68); u32(v) }
            func callIAT(_ k: String) { c += [0xFF, 0x15]; u32(iat[k]!) }
            func callEaxSlot(_ slot: Int) {
                let disp = slot * 4
                if disp < 128 { c += [0xFF, 0x50, UInt8(disp)] }
                else { c += [0xFF, 0x90]; u32(UInt32(disp)) }
            }

            // Direct3DCreate9(32) -> esi
            pushI(32); callIAT("d3d9.dll!Direct3DCreate9")
            c += [0x89, 0xC6] // mov esi, eax

            // CreateDevice(esi, 0, 1, 0, 0x20, vaPP, vaDev) -> slot 16
            pushI(vaDev); pushI(vaPP); pushI(0x20); pushI(0); pushI(1); pushI(0); c.append(0x56)
            c += [0x8B, 0x06]; callEaxSlot(16)
            c += [0x8B, 0x3D]; u32(vaDev) // mov edi, [vaDev]

            // CreateTexture(edi, 16, 16, 1, 0, 21, 1, vaTex, 0) -> slot 23
            pushI(0); pushI(vaTex); pushI(1); pushI(21); pushI(0); pushI(1); pushI(16); pushI(16); c.append(0x57)
            c += [0x8B, 0x07]; callEaxSlot(23)
            c += [0x8B, 0x1D]; u32(vaTex) // mov ebx, [vaTex]

            // tex->LockRect(ebx, 0, vaLocked, 0, 0) -> slot 19
            pushI(0); pushI(0); pushI(vaLocked); pushI(0); c.append(0x53)
            c += [0x8B, 0x03]; callEaxSlot(19)

            // Fill 16x16 pixels at [vaLocked + 4] with 0xFF20E060
            c += [0x8B, 0x3D]; u32(vaLocked + 4) // mov edi, [vaLocked+4]
            c.append(0xB9); u32(256) // mov ecx, 256
            c.append(0xB8); u32(0xFF20_E060) // mov eax, 0xFF20E060
            c += [0xFC, 0xF3, 0xAB] // cld; rep stosd
            c += [0x8B, 0x3D]; u32(vaDev) // restore edi = [vaDev]

            // tex->UnlockRect(ebx, 0) -> slot 20
            pushI(0); c.append(0x53); c += [0x8B, 0x03]; callEaxSlot(20)

            // Clear(edi, 0, 0, 1, 0xFF103060, 1.0f, 0) -> slot 43
            pushI(0); pushI(0x3F80_0000); pushI(0xFF10_3060); pushI(1); pushI(0); pushI(0); c.append(0x57)
            c += [0x8B, 0x07]; callEaxSlot(43)

            // BeginScene(edi) -> slot 41
            c.append(0x57); c += [0x8B, 0x07]; callEaxSlot(41)
            // SetFVF(edi, 0x144) -> slot 89
            pushI(0x144); c.append(0x57); c += [0x8B, 0x07]; callEaxSlot(89)
            // SetTexture(edi, 0, ebx) -> slot 65
            c.append(0x53); pushI(0); c.append(0x57); c += [0x8B, 0x07]; callEaxSlot(65)
            // DrawPrimitiveUP(edi, 6 /* TRIANGLEFAN */, 2, vaQuad, 28) -> slot 83
            pushI(28); pushI(vaQuad); pushI(2); pushI(6); c.append(0x57)
            c += [0x8B, 0x07]; callEaxSlot(83)
            // EndScene(edi) -> slot 42
            c.append(0x57); c += [0x8B, 0x07]; callEaxSlot(42)
            // Present(edi, 0, 0, 0, 0) -> slot 17
            pushI(0); pushI(0); pushI(0); pushI(0); c.append(0x57)
            c += [0x8B, 0x07]; callEaxSlot(17)

            pushI(0); callIAT("kernel32.dll!ExitProcess")
            return c
        }
    }

    private static func buildKiriKiriColdPluginDLL() -> Data {
        let imports: [(String, [String])] = [
            ("kernel32.dll", ["GetCurrentThreadId"])
        ]
        let v2linkOffset: UInt32 = 0x20
        return assembleSyntheticPE32(isDLL: true, imports: imports, exports: [("V2Link", v2linkOffset)]) { layout, iat in
            let symStrVA = layout.allocBytes(Array("void ::TVPSetXP3ArchiveExtractionFilter(tTVPXP3ArchiveExtractionFilter)".utf8) + [0])
            let symArrVA = layout.allocBytes([
                UInt8(symStrVA & 0xFF), UInt8((symStrVA >> 8) & 0xFF),
                UInt8((symStrVA >> 16) & 0xFF), UInt8((symStrVA >> 24) & 0xFF)
            ])
            layout.addReloc(symArrVA - layout.imageBase)

            var c = [UInt8]()
            func u32(_ v: UInt32) { c += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }

            // DllMain(hInst, fdwReason, lpvReserved) at offset 0x00
            c += [0xFF, 0x15]
            layout.addReloc(layout.textRVA + UInt32(c.count))
            u32(iat["kernel32.dll!GetCurrentThreadId"]!)
            c += [0xB8, 0x01, 0x00, 0x00, 0x00] // mov eax, 1 (TRUE)
            c += [0xC2, 0x0C, 0x00] // ret 12
            while c.count < Int(v2linkOffset) { c.append(0x90) }

            // V2Link(iTVPFunctionExporter *exporter) at offset 0x20
            c += [0x55, 0x89, 0xE5, 0x83, 0xEC, 0x04] // push ebp; mov ebp, esp; sub esp, 4
            c += [0x8D, 0x45, 0xFC]                   // lea eax, [ebp-4]
            c += [0xC7, 0x00, 0x00, 0x00, 0x00, 0x00] // mov dword ptr [eax], 0
            c += [0x8B, 0x55, 0x08]                   // mov edx, [ebp+8] (exporter)
            c += [0x8B, 0x0A]                         // mov ecx, [edx] (vtable)
            c += [0x6A, 0x01]                         // push 1
            c.append(0x50)                            // push eax (&outPtr)
            c.append(0x68)
            layout.addReloc(layout.textRVA + UInt32(c.count))
            u32(symArrVA)                             // push symArrVA
            c.append(0x52)                            // push edx (this)
            c += [0xFF, 0x51, 0x04]                   // call [ecx+4] (QueryFunctionsByNarrowString)
            c += [0x83, 0xC4, 0x10]                   // add esp, 16 (__cdecl cleanup)
            c += [0x85, 0xC0]                         // test eax, eax
            let jz1Pos = c.count; c += [0x74, 0x00]
            c += [0x83, 0x7D, 0xFC, 0x00]             // cmp dword ptr [ebp-4], 0
            let jz2Pos = c.count; c += [0x74, 0x00]
            c += [0x31, 0xC0]                         // xor eax, eax (S_OK)
            let jmpPos = c.count; c += [0xEB, 0x00]
            let failPos = c.count
            c.append(0xB8); u32(0x8000_4005)          // mov eax, E_FAIL
            let donePos = c.count
            c[jz1Pos + 1] = UInt8(failPos - (jz1Pos + 2))
            c[jz2Pos + 1] = UInt8(failPos - (jz2Pos + 2))
            c[jmpPos + 1] = UInt8(donePos - (jmpPos + 2))
            c += [0x89, 0xEC, 0x5D, 0xC2, 0x04, 0x00] // mov esp, ebp; pop ebp; ret 4
            return c
        }
    }

    // MARK: - Phase 8a: Tier 3 GalDroidCore (Husk ARM64 / Pure DEX + ANGLE/MoltenVK)

    private final class DroidCaptureBox {
        var logMessages: [String] = []
        var hookedTexts: [String] = []
    }

    private static func initDroidCore(
        box: DroidCaptureBox,
        saveDir: URL,
        cacheDir: URL,
        jit: Bool,
        limitMB: UInt32
    ) -> (gal_result_t, OpaquePointer?) {
        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        cfg.jit_available = jit
        cfg.jit_enabled = jit
        cfg.jit_code_cache_limit_mb = limitMB
        cfg.host_userdata = Unmanaged.passUnretained(box).toOpaque()
        cfg.log_cb = { level, coreID, message, userdata in
            guard let userdata = userdata, let message = message else { return }
            let box = Unmanaged<DroidCaptureBox>.fromOpaque(userdata).takeUnretainedValue()
            let cid = coreID.map { String(cString: $0) } ?? "?"
            box.logMessages.append("\(level.rawValue):\(cid):\(String(cString: message))")
        }
        cfg.text_hook_cb = { speaker, text, userdata in
            guard let userdata = userdata, let text = text else { return }
            let box = Unmanaged<DroidCaptureBox>.fromOpaque(userdata).takeUnretainedValue()
            let sp = speaker.map { String(cString: $0) } ?? ""
            box.hookedTexts.append("\(sp):\(String(cString: text))")
        }
        var handle: OpaquePointer?
        let rc = saveDir.path.withCString { saveC in
            cacheDir.path.withCString { cacheC in
                "utf-8".withCString { encC in
                    cfg.save_dir_path = saveC
                    cfg.cache_dir_path = cacheC
                    cfg.default_encoding = encC
                    return gal_core_init("galnexus.droid", &cfg, &handle)
                }
            }
        }
        return (rc, handle)
    }

    func testPhase8ADroidCoreRegistered() throws {
        XCTAssertEqual(gal_core_droid_register(), GAL_OK)
        guard let descPtr = gal_core_find_descriptor("galnexus.droid") else {
            XCTFail("galnexus.droid descriptor not found")
            return
        }
        let d = descPtr.pointee
        XCTAssertEqual(String(cString: d.core_id), "galnexus.droid")
        XCTAssertEqual(d.engine_id, GAL_ENGINE_ANDROID_NATIVE_APK)
        XCTAssertEqual(d.supported_jit_backend, GAL_JIT_BACKEND_DROID_ARM_JIT)
        XCTAssertEqual(String(cString: d.license_spdx), "GPL-2.0-or-later")
        XCTAssertFalse(d.supports_savestates)
        XCTAssertTrue(d.supports_text_hook)

        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("galnexus_droid_self_\(UUID().uuidString)", isDirectory: true)
        let saveDir = tmpRoot.appendingPathComponent("save", isDirectory: true)
        let cacheDir = tmpRoot.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let box = DroidCaptureBox()
        var (initRC, handle) = Self.initDroidCore(box: box, saveDir: saveDir, cacheDir: cacheDir, jit: true, limitMB: 48)
        XCTAssertEqual(initRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = "__selftest__".withCString { rootC in
            "utf-8".withCString { encC in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = rootC
                launch.encoding_override = encC
                launch.viewport_width = 640
                launch.viewport_height = 480
                launch.viewport_scale = 1.0
                return gal_core_load_game(handle, &launch)
            }
        }
        XCTAssertEqual(loadRC, GAL_OK)
        XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
        XCTAssertEqual(surf.width, 640)
        XCTAssertEqual(surf.height, 480)
        XCTAssertNotNil(surf.pixel_buffer)

        let joinedLogs = box.logMessages.joined(separator: "\n")
        XCTAssertTrue(joinedLogs.contains("GalDroidCore selftest:"), "Missing selftest log: \(joinedLogs)")
        XCTAssertTrue(joinedLogs.contains("ANGLE=ready"), "Expected ANGLE=ready: \(joinedLogs)")
        XCTAssertTrue(joinedLogs.contains("MoltenVK=ready"), "Expected MoltenVK=ready: \(joinedLogs)")
        XCTAssertTrue(box.hookedTexts.contains(where: { $0.contains("GalDroidCore Ready") }))

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase8ATier1APKHijackNeverLaunchesDroidCore() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("GalDroidHijack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let xp3Magic = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01, 0x00])
        let dummyManifest = Data("<manifest package=\"io.galnexus.hijack\"/>".utf8)

        let hijackSpecs: [(name: String, entries: [(String, Data)], expectedEngine: EngineType)] = [
            ("krkr.apk", [("AndroidManifest.xml", dummyManifest), ("assets/startup.tjs", Data("// tjs".utf8)), ("assets/data.xp3", xp3Magic)], .kirikiri2),
            ("renpy.apk", [("AndroidManifest.xml", dummyManifest), ("assets/game/script.rpyc", Data("RPYC2".utf8))], .renpy),
            ("artemis.apk", [("AndroidManifest.xml", dummyManifest), ("assets/root.pfs", Data("pf8\0".utf8))], .artemis),
            ("rmmv.apk", [("AndroidManifest.xml", dummyManifest), ("assets/www/index.html", Data("<html></html>".utf8)), ("assets/www/js/rpg_core.js", Data("// mv".utf8))], .rpgMakerMV)
        ]

        for spec in hijackSpecs {
            let apkURL = tmpDir.appendingPathComponent(spec.name)
            try Self.buildStoredZIP(entries: spec.entries).write(to: apkURL)
            let res = EngineDetector.detect(at: apkURL)
            XCTAssertEqual(res.engine, spec.expectedEngine, "Expected \(spec.name) to detect as \(spec.expectedEngine), got \(res.engine)")
            XCTAssertTrue(res.isAPKHijack, "Expected Tier 1 APK hijack for \(spec.name)")
            XCTAssertNotEqual(res.engine.defaultCoreID, "galnexus.droid", "Hijack APK \(spec.name) must never launch GalDroidCore")
        }

        let dummyELF = Data([0x7F, 0x45, 0x4C, 0x46, 2, 1, 1, 0])
        let tier3Specs: [(name: String, entries: [(String, Data)], expectedEngine: EngineType)] = [
            ("unity.apk", [("AndroidManifest.xml", dummyManifest), ("lib/arm64-v8a/libunity.so", dummyELF), ("lib/arm64-v8a/libil2cpp.so", dummyELF)], .androidUnity),
            ("godot.apk", [("AndroidManifest.xml", dummyManifest), ("lib/arm64-v8a/libgodot_android.so", dummyELF)], .androidGodot),
            ("ndk.apk", [("AndroidManifest.xml", dummyManifest), ("lib/arm64-v8a/libgaldemo.so", dummyELF)], .androidNativeAPK)
        ]

        for spec in tier3Specs {
            let apkURL = tmpDir.appendingPathComponent(spec.name)
            try Self.buildStoredZIP(entries: spec.entries).write(to: apkURL)
            let res = EngineDetector.detect(at: apkURL)
            XCTAssertEqual(res.engine, spec.expectedEngine, "Expected \(spec.name) to detect as \(spec.expectedEngine), got \(res.engine)")
            XCTAssertFalse(res.isAPKHijack, "Tier 3 APK \(spec.name) must not be classified as Tier 1 hijack")
            XCTAssertEqual(res.engine.defaultCoreID, "galnexus.droid", "Tier 3 APK \(spec.name) must route to GalDroidCore")
            XCTAssertEqual(res.engine.camp, .tier3Android)
            XCTAssertTrue(res.engine.isPlayableInCurrentBuild)
        }
    }

    func testPhase8AReal64BitAndroidNDKAPKRenderTouchAudioAndMemory() throws {
        XCTAssertEqual(gal_core_droid_register(), GAL_OK)

        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("GalDroidNDK64-\(UUID().uuidString)", isDirectory: true)
        let gameDir = tmpRoot.appendingPathComponent("game", isDirectory: true)
        let saveDir = tmpRoot.appendingPathComponent("save", isDirectory: true)
        let cacheDir = tmpRoot.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let apkURL = gameDir.appendingPathComponent("base.apk")
        let elf64SO = Self.buildAndroidNDKDemoELF64()
        let apkData = Self.buildStoredZIP(entries: [
            ("AndroidManifest.xml", Data("<manifest package=\"io.galnexus.ndkdemo\"/>".utf8)),
            ("lib/arm64-v8a/libgaldemo.so", elf64SO)
        ])
        try apkData.write(to: apkURL)

        let detection = EngineDetector.detect(at: apkURL)
        XCTAssertEqual(detection.engine, .androidNativeAPK)
        XCTAssertFalse(detection.isAPKHijack)
        XCTAssertEqual(detection.engine.defaultCoreID, "galnexus.droid")

        let box = DroidCaptureBox()
        var (createRC, handle) = Self.initDroidCore(box: box, saveDir: saveDir, cacheDir: cacheDir, jit: true, limitMB: 48)
        XCTAssertEqual(createRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = gameDir.path.withCString { rootC in
            apkURL.path.withCString { entryC in
                "utf-8".withCString { encC in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = rootC
                    launch.entry_file_path = entryC
                    launch.encoding_override = encC
                    launch.viewport_width = 320
                    launch.viewport_height = 240
                    launch.viewport_scale = 1.0
                    return gal_core_load_game(handle, &launch)
                }
            }
        }
        let loadErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "GalDroidCore NDK APK load failed: \(loadErr) logs=\(box.logMessages)")

        // Wait for ANativeWindow_lock/unlockAndPost initial blue render (RGBA 0x10, 0x40, 0xFF, 0xFF)
        var sawBlue = false
        for _ in 0..<200 {
            XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)
            var surf = gal_video_surface_t()
            if gal_core_get_video_surface(handle, &surf) == GAL_OK,
               surf.backend == GAL_SURFACE_BACKEND_SOFTWARE_BUFFER,
               let px = surf.pixel_buffer {
                let b = px.assumingMemoryBound(to: UInt8.self)
                if b[0] == 0x10 && b[1] == 0x40 && b[2] == 0xFF && b[3] == 0xFF {
                    sawBlue = true
                    break
                }
            }
            usleep(10_000)
        }
        XCTAssertTrue(sawBlue, "Expected NDK AArch64 ANativeWindow initial blue frame; logs=\(box.logMessages)")

        // Verify x18 preservation + Linux svc #0 (getpid) pass-through log
        let joinedInitLogs = box.logMessages.joined(separator: "\n")
        XCTAssertTrue(joinedInitLogs.contains("ARM64 NDK x18+svc OK"), "Expected x18+svc verification log: \(joinedInitLogs)")

        // Verify OpenSL ES 48kHz stereo 440Hz PCM waveform capture
        var peakAudio: Float = 0.0
        var pcm = [Float](repeating: 0.0, count: 512 * 2)
        for _ in 0..<100 {
            let frames = pcm.withUnsafeMutableBufferPointer { buf in
                gal_core_audio_callback(handle, buf.baseAddress, 512, 48000, 2)
            }
            for s in pcm.prefix(Int(frames) * 2) {
                XCTAssertFalse(s.isNaN)
                let a = abs(s)
                if a > peakAudio { peakAudio = a }
            }
            if peakAudio > 0.05 { break }
            usleep(10_000)
        }
        XCTAssertGreaterThan(peakAudio, 0.05, "Expected audible OpenSL ES 440Hz waveform; logs=\(box.logMessages)")

        // Send pointer touch event -> AInputQueue looper callback repaints emerald green (RGBA 0x50, 0xE0, 0x30, 0xFF)
        var downEvt = gal_input_event_t()
        downEvt.type = GAL_INPUT_POINTER_DOWN
        downEvt.x = 0.5
        downEvt.y = 0.5
        downEvt.pointer_id = 0
        XCTAssertEqual(gal_core_send_input(handle, &downEvt), GAL_OK)

        var upEvt = gal_input_event_t()
        upEvt.type = GAL_INPUT_POINTER_UP
        upEvt.x = 0.5
        upEvt.y = 0.5
        upEvt.pointer_id = 0
        XCTAssertEqual(gal_core_send_input(handle, &upEvt), GAL_OK)

        var sawGreen = false
        for _ in 0..<200 {
            XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)
            var surf = gal_video_surface_t()
            if gal_core_get_video_surface(handle, &surf) == GAL_OK,
               surf.backend == GAL_SURFACE_BACKEND_SOFTWARE_BUFFER,
               let px = surf.pixel_buffer {
                let b = px.assumingMemoryBound(to: UInt8.self)
                if b[0] == 0x50 && b[1] == 0xE0 && b[2] == 0x30 && b[3] == 0xFF {
                    sawGreen = true
                    break
                }
            }
            usleep(10_000)
        }
        XCTAssertTrue(sawGreen, "Expected NDK AInputQueue touch repaint to emerald green; logs=\(box.logMessages)")
        XCTAssertTrue(box.logMessages.joined(separator: "\n").contains("ARM64 NDK touch->green"))

        // 4GB RAM ceiling enforcement (< 1.3 GB)
        var vmInfo = task_vm_info_data_t()
        var infoCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kernRC = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &infoCount)
            }
        }
        XCTAssertEqual(kernRC, KERN_SUCCESS)
        XCTAssertLessThan(vmInfo.phys_footprint, 1_300 * 1024 * 1024, "GalDroidCore exceeded 1.3GB RAM ceiling")

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    func testPhase8AMoltenVKVulkanAvailabilityAndDEXNonJITFallback() throws {
        XCTAssertEqual(gal_core_droid_register(), GAL_OK)

        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("GalDroidDEX-\(UUID().uuidString)", isDirectory: true)
        let gameDir = tmpRoot.appendingPathComponent("game", isDirectory: true)
        let saveDir = tmpRoot.appendingPathComponent("save", isDirectory: true)
        let cacheDir = tmpRoot.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let apkURL = gameDir.appendingPathComponent("pure_dex.apk")
        let dexBytes = Self.buildMinimalDEX035()
        let apkBytes = Self.buildStoredZIP(entries: [
            ("AndroidManifest.xml", Data("<manifest package=\"com.galnexus.test\"/>".utf8)),
            ("classes.dex", dexBytes)
        ])
        try apkBytes.write(to: apkURL)

        let box = DroidCaptureBox()
        var (createRC, handle) = Self.initDroidCore(box: box, saveDir: saveDir, cacheDir: cacheDir, jit: false, limitMB: 32)
        XCTAssertEqual(createRC, GAL_OK)
        XCTAssertNotNil(handle)

        let loadRC = gameDir.path.withCString { rootC in
            apkURL.path.withCString { entryC in
                "utf-8".withCString { encC in
                    var launch = gal_game_launch_params_t()
                    launch.game_root_path = rootC
                    launch.entry_file_path = entryC
                    launch.encoding_override = encC
                    launch.viewport_width = 320
                    launch.viewport_height = 240
                    launch.viewport_scale = 1.0
                    return gal_core_load_game(handle, &launch)
                }
            }
        }
        let loadErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
        XCTAssertEqual(loadRC, GAL_OK, "Zero-JIT DEX APK load failed: \(loadErr) logs=\(box.logMessages)")
        XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handle, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertEqual(surf.pixel_format, GAL_PIXEL_FORMAT_RGBA8888)
        guard let pxPtr = surf.pixel_buffer else {
            XCTFail("Expected non-null RGBA pixel buffer from Pure DEX VM")
            return
        }
        let pxCount = Int(surf.width) * Int(surf.height)
        let bytes = UnsafeBufferPointer(start: pxPtr.assumingMemoryBound(to: UInt8.self), count: pxCount * 4)
        XCTAssertTrue(bytes.contains(where: { $0 != 0 }), "Pure DEX framebuffer should contain non-zero pixels")

        let logs = box.logMessages.joined(separator: "\n")
        XCTAssertTrue(logs.contains("Pure DEX Zero-JIT mode active"), "Expected Pure DEX mode log: \(logs)")
        XCTAssertTrue(logs.contains("Lcom/galnexus/test/DemoView;"), "Expected DemoView loaded in DEX VM: \(logs)")

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }

    // MARK: - Phase 8a Synthetic APK / ELF64 / DEX Builders

    private static func crc32IEEE(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }

    private static func adler32Checksum(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }

    private static func sha1Digest(_ data: Data) -> Data {
        func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 { (v << n) | (v >> (32 - n)) }
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while (msg.count % 64) != 56 { msg.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            msg.append(UInt8((bitLen >> shift) & 0xFF))
        }
        var h0: UInt32 = 0x6745_2301
        var h1: UInt32 = 0xEFCD_AB89
        var h2: UInt32 = 0x98BA_DCFE
        var h3: UInt32 = 0x1032_5476
        var h4: UInt32 = 0xC3D2_E1F0
        var w = [UInt32](repeating: 0, count: 80)
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                let j = chunkStart + i * 4
                w[i] = (UInt32(msg[j]) << 24) | (UInt32(msg[j + 1]) << 16) | (UInt32(msg[j + 2]) << 8) | UInt32(msg[j + 3])
            }
            for i in 16..<80 {
                w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
            }
            var a = h0, b = h1, c = h2, d = h3, e = h4
            for i in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch i {
                case 0..<20:
                    f = (b & c) | ((~b) & d); k = 0x5A82_7999
                case 20..<40:
                    f = b ^ c ^ d; k = 0x6ED9_EBA1
                case 40..<60:
                    f = (b & c) | (b & d) | (c & d); k = 0x8F1B_BCDC
                default:
                    f = b ^ c ^ d; k = 0xCA62_C1D6
                }
                let temp = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = rotl(b, 30); b = a; a = temp
            }
            h0 &+= a; h1 &+= b; h2 &+= c; h3 &+= d; h4 &+= e
        }
        var out = Data()
        for h in [h0, h1, h2, h3, h4] {
            for shift in stride(from: 24, through: 0, by: -8) {
                out.append(UInt8((h >> shift) & 0xFF))
            }
        }
        return out
    }

    private static func buildStoredZIP(entries: [(String, Data)]) -> Data {
        func appendLE16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendLE32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
        }
        var archive = Data()
        var central = Data()
        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32IEEE(payload)
            let size = UInt32(payload.count)
            let localOffset = UInt32(archive.count)

            appendLE32(&archive, 0x0403_4B50)
            appendLE16(&archive, 20)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE32(&archive, crc)
            appendLE32(&archive, size)
            appendLE32(&archive, size)
            appendLE16(&archive, UInt16(nameData.count))
            appendLE16(&archive, 0)
            archive.append(nameData)
            archive.append(payload)

            appendLE32(&central, 0x0201_4B50)
            appendLE16(&central, 20)
            appendLE16(&central, 20)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE32(&central, crc)
            appendLE32(&central, size)
            appendLE32(&central, size)
            appendLE16(&central, UInt16(nameData.count))
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE32(&central, 0)
            appendLE32(&central, localOffset)
            central.append(nameData)
        }
        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(central.count)
        archive.append(central)

        appendLE32(&archive, 0x0605_4B50)
        appendLE16(&archive, 0)
        appendLE16(&archive, 0)
        appendLE16(&archive, UInt16(entries.count))
        appendLE16(&archive, UInt16(entries.count))
        appendLE32(&archive, cdSize)
        appendLE32(&archive, cdOffset)
        appendLE16(&archive, 0)
        return archive
    }

    private struct Arm64Asm {
        var bytes = [UInt8]()
        var labels = [String: Int]()
        var fixups = [(pos: Int, kind: String, target: String, rd: UInt32, cond: UInt32)]()

        mutating func mark(_ name: String) { labels[name] = bytes.count }
        mutating func emit(_ insn: UInt32) {
            bytes.append(UInt8(insn & 0xFF))
            bytes.append(UInt8((insn >> 8) & 0xFF))
            bytes.append(UInt8((insn >> 16) & 0xFF))
            bytes.append(UInt8((insn >> 24) & 0xFF))
        }
        mutating func nop() { emit(0xD503_201F) }
        mutating func ret() { emit(0xD65F_03C0) }
        mutating func svc0() { emit(0xD400_0001) }
        mutating func blr(_ rn: UInt32) { emit(0xD63F_0000 | (rn << 5)) }
        mutating func mov64(_ rd: UInt32, _ rm: UInt32) { emit(0xAA00_03E0 | (rm << 16) | rd) }
        mutating func mov32(_ rd: UInt32, _ rm: UInt32) { emit(0x2A00_03E0 | (rm << 16) | rd) }
        mutating func movz64(_ rd: UInt32, _ imm: UInt16) { emit(0xD280_0000 | (UInt32(imm) << 5) | rd) }
        mutating func movz32(_ rd: UInt32, _ imm: UInt16) { emit(0x5280_0000 | (UInt32(imm) << 5) | rd) }
        mutating func movk32Hi(_ rd: UInt32, _ imm: UInt16) { emit(0x72A0_0000 | (UInt32(imm) << 5) | rd) }
        mutating func add64Imm(_ rd: UInt32, _ rn: UInt32, _ imm: UInt32) { emit(0x9100_0000 | (imm << 10) | (rn << 5) | rd) }
        mutating func add32Imm(_ rd: UInt32, _ rn: UInt32, _ imm: UInt32) { emit(0x1100_0000 | (imm << 10) | (rn << 5) | rd) }
        mutating func sub64Imm(_ rd: UInt32, _ rn: UInt32, _ imm: UInt32) { emit(0xD100_0000 | (imm << 10) | (rn << 5) | rd) }
        mutating func sub32Imm(_ rd: UInt32, _ rn: UInt32, _ imm: UInt32) { emit(0x5100_0000 | (imm << 10) | (rn << 5) | rd) }
        mutating func add64Reg(_ rd: UInt32, _ rn: UInt32, _ rm: UInt32) { emit(0x8B00_0000 | (rm << 16) | (rn << 5) | rd) }
        mutating func cmp64Reg(_ rn: UInt32, _ rm: UInt32) { emit(0xEB00_001F | (rm << 16) | (rn << 5)) }
        mutating func cmp32Reg(_ rn: UInt32, _ rm: UInt32) { emit(0x6B00_001F | (rm << 16) | (rn << 5)) }
        mutating func cmp64Zero(_ rn: UInt32) { emit(0xF100_001F | (rn << 5)) }
        mutating func cmp32Zero(_ rn: UInt32) { emit(0x7100_001F | (rn << 5)) }
        mutating func ldr64(_ rt: UInt32, _ rn: UInt32, _ off: UInt32) { emit(0xF940_0000 | ((off / 8) << 10) | (rn << 5) | rt) }
        mutating func str64(_ rt: UInt32, _ rn: UInt32, _ off: UInt32) { emit(0xF900_0000 | ((off / 8) << 10) | (rn << 5) | rt) }
        mutating func ldr32(_ rt: UInt32, _ rn: UInt32, _ off: UInt32) { emit(0xB940_0000 | ((off / 4) << 10) | (rn << 5) | rt) }
        mutating func str32(_ rt: UInt32, _ rn: UInt32, _ off: UInt32) { emit(0xB900_0000 | ((off / 4) << 10) | (rn << 5) | rt) }
        mutating func stp64(_ rt: UInt32, _ rt2: UInt32, _ rn: UInt32, _ off: UInt32) {
            emit(0xA900_0000 | (((off / 8) & 0x7F) << 15) | (rt2 << 10) | (rn << 5) | rt)
        }
        mutating func ldp64(_ rt: UInt32, _ rt2: UInt32, _ rn: UInt32, _ off: UInt32) {
            emit(0xA940_0000 | (((off / 8) & 0x7F) << 15) | (rt2 << 10) | (rn << 5) | rt)
        }
        mutating func adrpToPage(_ rd: UInt32, currentVAddr: UInt32, targetPageVAddr: UInt32) {
            let pageDelta = (Int32(targetPageVAddr & ~0xFFF) - Int32(currentVAddr & ~0xFFF)) >> 12
            let u = UInt32(bitPattern: pageDelta)
            emit(0x9000_0000 | ((u & 0x3) << 29) | (((u >> 2) & 0x7FFFF) << 5) | rd)
        }
        mutating func b(_ label: String) { fixups.append((bytes.count, "b", label, 0, 0)); emit(0) }
        mutating func bl(_ label: String) { fixups.append((bytes.count, "bl", label, 0, 0)); emit(0) }
        mutating func adr(_ rd: UInt32, _ label: String) { fixups.append((bytes.count, "adr", label, rd, 0)); emit(0) }
        mutating func cbz64(_ rt: UInt32, _ label: String) { fixups.append((bytes.count, "cbz64", label, rt, 0)); emit(0) }
        mutating func cbnz32(_ rt: UInt32, _ label: String) { fixups.append((bytes.count, "cbnz32", label, rt, 0)); emit(0) }
        mutating func cbz32(_ rt: UInt32, _ label: String) { fixups.append((bytes.count, "cbz32", label, rt, 0)); emit(0) }
        mutating func bCond(_ cond: UInt32, _ label: String) { fixups.append((bytes.count, "bcond", label, 0, cond)); emit(0) }

        mutating func finalize() -> [UInt8] {
            for fx in fixups {
                let target = labels[fx.target]!
                let diffBytes = Int32(target - fx.pos)
                let diffWords = UInt32(bitPattern: diffBytes >> 2)
                let insn: UInt32
                switch fx.kind {
                case "b":
                    insn = 0x1400_0000 | (diffWords & 0x03FF_FFFF)
                case "bl":
                    insn = 0x9400_0000 | (diffWords & 0x03FF_FFFF)
                case "adr":
                    let u = UInt32(bitPattern: diffBytes)
                    insn = 0x1000_0000 | ((u & 0x3) << 29) | (((u >> 2) & 0x7FFFF) << 5) | fx.rd
                case "cbz64":
                    insn = 0xB400_0000 | ((diffWords & 0x7FFFF) << 5) | fx.rd
                case "cbnz32":
                    insn = 0x3500_0000 | ((diffWords & 0x7FFFF) << 5) | fx.rd
                case "cbz32":
                    insn = 0x3400_0000 | ((diffWords & 0x7FFFF) << 5) | fx.rd
                default: // bcond
                    insn = 0x5400_0000 | ((diffWords & 0x7FFFF) << 5) | fx.cond
                }
                bytes[fx.pos + 0] = UInt8(insn & 0xFF)
                bytes[fx.pos + 1] = UInt8((insn >> 8) & 0xFF)
                bytes[fx.pos + 2] = UInt8((insn >> 16) & 0xFF)
                bytes[fx.pos + 3] = UInt8((insn >> 24) & 0xFF)
            }
            return bytes
        }
    }

    private static func buildAndroidNDKDemoELF64() -> Data {
        var elf = Data(repeating: 0, count: 0x8000)
        func writeU16(_ off: Int, _ v: UInt16) {
            elf[off + 0] = UInt8(v & 0xFF); elf[off + 1] = UInt8((v >> 8) & 0xFF)
        }
        func writeU32(_ off: Int, _ v: UInt32) {
            elf[off + 0] = UInt8(v & 0xFF); elf[off + 1] = UInt8((v >> 8) & 0xFF)
            elf[off + 2] = UInt8((v >> 16) & 0xFF); elf[off + 3] = UInt8((v >> 24) & 0xFF)
        }
        func writeU64(_ off: Int, _ v: UInt64) {
            for i in 0..<8 { elf[off + i] = UInt8((v >> (i * 8)) & 0xFF) }
        }
        func writeBytes(_ off: Int, _ d: [UInt8]) {
            for (i, b) in d.enumerated() { elf[off + i] = b }
        }
        func elfHash(_ name: String) -> UInt32 {
            var h: UInt32 = 0
            for b in name.utf8 {
                h = (h << 4) &+ UInt32(b)
                let g = h & 0xF000_0000
                if g != 0 { h ^= g >> 24 }
                h &= ~g
            }
            return h
        }

        // ELF64 Header (64 bytes)
        writeBytes(0, [0x7F, 0x45, 0x4C, 0x46, 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        writeU16(16, 3)       // ET_DYN
        writeU16(18, 183)     // EM_AARCH64
        writeU32(20, 1)       // EV_CURRENT
        writeU64(24, 0x1000)  // e_entry
        writeU64(32, 0x40)    // e_phoff
        writeU64(40, 0x0E00)  // e_shoff (4 section headers at 0x0E00)
        writeU32(48, 0)
        writeU16(52, 64)      // e_ehsize
        writeU16(54, 56)      // e_phentsize
        writeU16(56, 3)       // e_phnum
        writeU16(58, 64)      // e_shentsize
        writeU16(60, 4)       // e_shnum
        writeU16(62, 0)       // e_shstrndx

        // Program Headers (0x40, 3 * 56 bytes)
        func writePhdr(_ idx: Int, type: UInt32, flags: UInt32, off: UInt64, vaddr: UInt64, filesz: UInt64, memsz: UInt64, align: UInt64) {
            let p = 0x40 + idx * 56
            writeU32(p + 0, type); writeU32(p + 4, flags)
            writeU64(p + 8, off); writeU64(p + 16, vaddr); writeU64(p + 24, vaddr)
            writeU64(p + 32, filesz); writeU64(p + 40, memsz); writeU64(p + 48, align)
        }

        // Dynamic Symbols
        let importedSyms = [
            "__android_log_write",
            "ANativeWindow_lock",
            "ANativeWindow_unlockAndPost",
            "ALooper_forThread",
            "AInputQueue_attachLooper",
            "AInputQueue_getEvent",
            "AInputQueue_finishEvent",
            "slCreateEngine",
            "SL_IID_ENGINE",
            "SL_IID_PLAY",
            "SL_IID_ANDROIDSIMPLEBUFFERQUEUE"
        ]
        // Symbol 0: STN_UNDEF, Symbol 1: ANativeActivity_onCreate, Symbols 2..12: imports
        let symtabOff = 0x0300
        let strtabOff = 0x0200
        let hashOff = 0x0500
        let relaOff = 0x0600

        var strtab = [UInt8]([0])
        var symNames = [(name: String, defined: Bool, isObject: Bool, val: UInt64)]()
        symNames.append(("", false, false, 0))
        symNames.append(("ANativeActivity_onCreate", true, false, 0x1000))
        for imp in importedSyms {
            let isObj = imp.hasPrefix("SL_IID_")
            symNames.append((imp, false, isObj, 0))
        }

        for (idx, s) in symNames.enumerated() {
            let sp = symtabOff + idx * 24
            if idx == 0 {
                continue
            }
            let nameOff = UInt32(strtab.count)
            strtab.append(contentsOf: s.name.utf8)
            strtab.append(0)
            writeU32(sp + 0, nameOff)
            let stType: UInt8 = s.isObject ? 1 : 2 // STT_OBJECT / STT_FUNC
            elf[sp + 4] = (1 << 4) | stType        // STB_GLOBAL
            elf[sp + 5] = 0
            writeU16(sp + 6, s.defined ? 2 : 0)    // st_shndx (.text = sh[2])
            writeU64(sp + 8, s.val)
            writeU64(sp + 16, s.defined ? 64 : 0)
        }
        writeBytes(strtabOff, strtab)

        // SysV DT_HASH (nbucket = 8, nchain = symNames.count)
        let nbucket = 8
        let nchain = symNames.count
        var buckets = [UInt32](repeating: 0, count: nbucket)
        var chains = [UInt32](repeating: 0, count: nchain)
        for idx in 1..<symNames.count {
            let b = Int(elfHash(symNames[idx].name) % UInt32(nbucket))
            chains[idx] = buckets[b]
            buckets[b] = UInt32(idx)
        }
        writeU32(hashOff + 0, UInt32(nbucket))
        writeU32(hashOff + 4, UInt32(nchain))
        for (i, b) in buckets.enumerated() { writeU32(hashOff + 8 + i * 4, b) }
        for (i, c) in chains.enumerated() { writeU32(hashOff + 8 + (nbucket + i) * 4, c) }

        // DT_RELA (R_AARCH64_GLOB_DAT = 1025) targeting GOT at 0x4200 + idx*8
        for idx in 0..<importedSyms.count {
            let rp = relaOff + idx * 24
            let symIdx = UInt64(idx + 2)
            let gotVAddr = UInt64(0x4200 + idx * 8)
            writeU64(rp + 0, gotVAddr)
            writeU64(rp + 8, (symIdx << 32) | 1025) // R_AARCH64_GLOB_DAT
            writeU64(rp + 16, 0)
        }
        let relaSize = UInt64(importedSyms.count * 24)

        // PT_DYNAMIC at 0x4000
        let dynEntries: [(UInt64, UInt64)] = [
            (4, UInt64(hashOff)),      // DT_HASH
            (5, UInt64(strtabOff)),    // DT_STRTAB
            (6, UInt64(symtabOff)),    // DT_SYMTAB
            (7, UInt64(relaOff)),      // DT_RELA
            (8, relaSize),             // DT_RELASZ
            (9, 24),                   // DT_RELAENT
            (10, UInt64(strtab.count)), // DT_STRSZ
            (11, 24),                  // DT_SYMENT
            (0, 0)                     // DT_NULL
        ]
        for (i, entry) in dynEntries.enumerated() {
            writeU64(0x4000 + i * 16, entry.0)
            writeU64(0x4000 + i * 16 + 8, entry.1)
        }
        writePhdr(0, type: 1, flags: 5, off: 0x0000, vaddr: 0x0000, filesz: 0x4000, memsz: 0x4000, align: 0x4000)
        writePhdr(1, type: 1, flags: 6, off: 0x4000, vaddr: 0x4000, filesz: 0x4000, memsz: 0x4000, align: 0x4000)
        writePhdr(2, type: 2, flags: 6, off: 0x4000, vaddr: 0x4000, filesz: UInt64(dynEntries.count * 16), memsz: UInt64(dynEntries.count * 16), align: 8)

        // RW Strings & Static Buffers in 0x4300..0x45FF
        writeBytes(0x4300, Array("GalDemo64\0".utf8))
        writeBytes(0x4310, Array("ARM64 NDK x18+svc OK\0".utf8))
        writeBytes(0x4330, Array("ARM64 NDK touch->green\0".utf8))
        writeU32(0x43D0, 0x8000_07BD); writeU32(0x43D4, 2) // SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE, numBuffers=2
        writeU32(0x43D8, 2); writeU32(0x43DC, 2) // SL_DATAFORMAT_PCM, 2ch
        writeU32(0x43E0, 48_000_000)             // SL_SAMPLINGRATE_48
        writeU32(0x43E4, 16); writeU32(0x43E8, 16)
        writeU32(0x43EC, 3); writeU32(0x43F0, 2) // SPEAKER_FL|FR, LITTLEENDIAN
        writeU32(0x4438, 1)                      // SLboolean req[0] = TRUE

        // 2048 frames (8192 bytes) of 48kHz stereo 440Hz sine wave at 0x4500
        for frame in 0..<2048 {
            let angle = 2.0 * Double.pi * 440.0 * Double(frame) / 48000.0
            let sample = Int16(sin(angle) * 16000.0)
            let lo = UInt8(UInt16(bitPattern: sample) & 0xFF)
            let hi = UInt8((UInt16(bitPattern: sample) >> 8) & 0xFF)
            let off = 0x4500 + frame * 4
            elf[off + 0] = lo; elf[off + 1] = hi
            elf[off + 2] = lo; elf[off + 3] = hi
        }

        // Assemble .text starting at vaddr 0x1000 (entire .text fits inside 0x1000..<0x2000 so page(pc)==0x1000)
        var a = Arm64Asm()
        let baseVAddr: UInt32 = 0x1000
        func curVAddr() -> UInt32 { baseVAddr + UInt32(a.bytes.count) }

        // ANativeActivity_onCreate(x0 = activity, x1 = saved, x2 = size) at 0x1000
        a.mark("ANativeActivity_onCreate")
        a.sub64Imm(31, 31, 48)
        a.stp64(29, 30, 31, 0)
        a.stp64(19, 20, 31, 16)
        a.mov64(19, 0) // x19 = activity

        // activity->callbacks->onNativeWindowCreated (+56), onInputQueueCreated (+88)
        a.ldr64(9, 19, 0)
        a.adr(10, "onNativeWindowCreated")
        a.str64(10, 9, 56)
        a.adr(10, "onInputQueueCreated")
        a.str64(10, 9, 88)

        // Verify x18 TLS remap + inline Linux svc #0 (__NR_getpid = 172)
        a.mov64(18, 19)
        a.mov64(20, 18)
        a.cmp64Reg(20, 19)
        a.bCond(1, "skip_svc_log") // NE
        a.movz64(8, 172)
        a.svc0()
        a.cmp64Zero(0)
        a.bCond(13, "skip_svc_log") // LE (expect getpid > 0)
        a.movz32(0, 4)
        a.adrpToPage(1, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(1, 1, 0x300)
        a.adrpToPage(2, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(2, 2, 0x310)
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x200) // __android_log_write
        a.blr(16)
        a.mark("skip_svc_log")

        // Start OpenSL ES 440Hz playback
        a.bl("start_opensles")
        a.ldp64(19, 20, 31, 16)
        a.ldp64(29, 30, 31, 0)
        a.add64Imm(31, 31, 48)
        a.ret()

        // onNativeWindowCreated(x0 = activity, x1 = window)
        a.mark("onNativeWindowCreated")
        a.sub64Imm(31, 31, 32)
        a.stp64(29, 30, 31, 0)
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.str64(1, 9, 0x350) // g_window = window
        a.mov64(0, 1)
        a.movz32(1, 0x4010); a.movk32Hi(1, 0xFFFF) // RGBA(0x10, 0x40, 0xFF, 0xFF)
        a.bl("fill_window")
        a.ldp64(29, 30, 31, 0)
        a.add64Imm(31, 31, 32)
        a.ret()

        // onInputQueueCreated(x0 = activity, x1 = queue)
        a.mark("onInputQueueCreated")
        a.sub64Imm(31, 31, 32)
        a.stp64(29, 30, 31, 0)
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.str64(1, 9, 0x358) // g_inputQueue = queue
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x218) // ALooper_forThread
        a.blr(16)
        a.mov64(1, 0) // looper
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x358) // queue
        a.movz32(2, 1) // ident
        a.adr(3, "input_cb")
        a.movz64(4, 0) // data = NULL
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x220) // AInputQueue_attachLooper
        a.blr(16)
        a.ldp64(29, 30, 31, 0)
        a.add64Imm(31, 31, 32)
        a.ret()

        // input_cb(w0 = fd, w1 = events, x2 = data) -> int
        a.mark("input_cb")
        a.sub64Imm(31, 31, 48)
        a.stp64(29, 30, 31, 0)
        a.stp64(19, 20, 31, 16)
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(19, 9, 0x358)
        a.cbz64(19, "input_done")
        a.mark("input_loop")
        a.mov64(0, 19)
        a.adrpToPage(1, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(1, 1, 0x390) // &g_inputEventPtr
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x228) // AInputQueue_getEvent
        a.blr(16)
        a.cmp32Zero(0)
        a.bCond(11, "input_done") // LT
        a.mov64(0, 19)
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(1, 9, 0x390)
        a.movz32(2, 1) // handled = 1
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x230) // AInputQueue_finishEvent
        a.blr(16)
        a.movz32(0, 4)
        a.adrpToPage(1, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(1, 1, 0x300)
        a.adrpToPage(2, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(2, 2, 0x330)
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x200) // __android_log_write
        a.blr(16)
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(0, 9, 0x350)
        a.movz32(1, 0xE050); a.movk32Hi(1, 0xFF30) // RGBA(0x50, 0xE0, 0x30, 0xFF)
        a.bl("fill_window")
        a.b("input_loop")
        a.mark("input_done")
        a.movz32(0, 1)
        a.ldp64(19, 20, 31, 16)
        a.ldp64(29, 30, 31, 0)
        a.add64Imm(31, 31, 48)
        a.ret()

        // fill_window(x0 = window, w1 = rgbaColor)
        a.mark("fill_window")
        a.sub64Imm(31, 31, 48)
        a.stp64(29, 30, 31, 0)
        a.stp64(19, 20, 31, 16)
        a.mov64(19, 0)
        a.mov32(20, 1)
        a.cbz64(19, "fw_done")
        a.mov64(0, 19)
        a.adrpToPage(1, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(1, 1, 0x3A0)
        a.movz64(2, 0)
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x208) // ANativeWindow_lock
        a.blr(16)
        a.cbnz32(0, "fw_done")
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(9, 9, 0x3A0)
        a.ldr32(2, 9, 0)   // width
        a.ldr32(3, 9, 4)   // height
        a.ldr32(4, 9, 8)   // stride
        a.ldr64(5, 9, 16)  // bits
        a.cbz64(5, "fw_unlock")
        a.add64Reg(8, 4, 4); a.add64Reg(8, 8, 8) // x8 = stride * 4 bytes
        a.movz32(6, 0) // y = 0
        a.mark("fw_row")
        a.cmp32Reg(6, 3)
        a.bCond(10, "fw_unlock") // GE
        a.mov64(10, 5)
        a.mov32(11, 2)
        a.mark("fw_col")
        a.cbz32(11, "fw_next_row")
        a.str32(20, 10, 0)
        a.add64Imm(10, 10, 4)
        a.sub32Imm(11, 11, 1)
        a.b("fw_col")
        a.mark("fw_next_row")
        a.add64Reg(5, 5, 8)
        a.add32Imm(6, 6, 1)
        a.b("fw_row")
        a.mark("fw_unlock")
        a.mov64(0, 19)
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x210) // ANativeWindow_unlockAndPost
        a.blr(16)
        a.mark("fw_done")
        a.ldp64(19, 20, 31, 16)
        a.ldp64(29, 30, 31, 0)
        a.add64Imm(31, 31, 48)
        a.ret()

        // start_opensles()
        a.mark("start_opensles")
        a.sub64Imm(31, 31, 32)
        a.stp64(29, 30, 31, 0)

        // slCreateEngine(&g_slEngineObj, 0, NULL, 0, NULL, NULL)
        a.adrpToPage(0, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.add64Imm(0, 0, 0x360)
        a.movz32(1, 0); a.movz64(2, 0); a.movz32(3, 0); a.movz64(4, 0); a.movz64(5, 0)
        a.adrpToPage(16, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(16, 16, 0x238) // slCreateEngine
        a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*engineObj)->Realize(engineObj, 0) [slot 0]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000); a.ldr64(0, 9, 0x360)
        a.movz32(1, 0)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 0); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*engineObj)->GetInterface(engineObj, SL_IID_ENGINE, &g_slEngineItf) [slot 3 = +24]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x360)
        a.ldr64(1, 9, 0x240); a.ldr64(1, 1, 0)
        a.add64Imm(2, 9, 0x368)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 24); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*engineItf)->CreateOutputMix(engineItf, &g_slOutputMixObj, 0, NULL, NULL) [slot 7 = +56]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x368)
        a.add64Imm(1, 9, 0x370)
        a.movz32(2, 0); a.movz64(3, 0); a.movz64(4, 0)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 56); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*outputMixObj)->Realize(outputMixObj, 0) [slot 0]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x370)
        a.movz32(1, 0)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 0); a.blr(16)
        a.cbnz32(0, "sl_done")

        // Fill SLDataSource (0x4400), SLDataLocator_OutputMix (0x4410), SLDataSink (0x4420), ids (0x4430)
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.add64Imm(10, 9, 0x3D0); a.str64(10, 9, 0x400)
        a.add64Imm(10, 9, 0x3D8); a.str64(10, 9, 0x408)
        a.movz32(10, 4); a.str32(10, 9, 0x410)
        a.ldr64(10, 9, 0x370); a.str64(10, 9, 0x418)
        a.add64Imm(10, 9, 0x410); a.str64(10, 9, 0x420)
        a.movz64(10, 0); a.str64(10, 9, 0x428)
        a.ldr64(10, 9, 0x250); a.ldr64(10, 10, 0); a.str64(10, 9, 0x430) // SL_IID_ANDROIDSIMPLEBUFFERQUEUE

        // (*engineItf)->CreateAudioPlayer(..., &g_slPlayerObj, &src, &snk, 1, ids, req) [slot 2 = +16]
        a.ldr64(0, 9, 0x368)
        a.add64Imm(1, 9, 0x378)
        a.add64Imm(2, 9, 0x400)
        a.add64Imm(3, 9, 0x420)
        a.movz32(4, 1)
        a.add64Imm(5, 9, 0x430)
        a.add64Imm(6, 9, 0x438)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 16); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*playerObj)->Realize(playerObj, 0) [slot 0]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x378); a.movz32(1, 0)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 0); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*playerObj)->GetInterface(playerObj, SL_IID_PLAY, &g_slPlayerPlayItf) [slot 3 = +24]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x378)
        a.ldr64(1, 9, 0x248); a.ldr64(1, 1, 0)
        a.add64Imm(2, 9, 0x380)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 24); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*playerObj)->GetInterface(playerObj, SL_IID_ANDROIDSIMPLEBUFFERQUEUE, &g_slPlayerBQItf) [slot 3 = +24]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x378)
        a.ldr64(1, 9, 0x250); a.ldr64(1, 1, 0)
        a.add64Imm(2, 9, 0x388)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 24); a.blr(16)
        a.cbnz32(0, "sl_done")

        // (*bqItf)->Enqueue(bqItf, pcm, 8192) twice [slot 0]
        for _ in 0..<2 {
            a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
            a.ldr64(0, 9, 0x388)
            a.add64Imm(1, 9, 0x500)
            a.movz32(2, 0x2000)
            a.ldr64(16, 0, 0); a.ldr64(16, 16, 0); a.blr(16)
        }

        // (*playItf)->SetPlayState(playItf, SL_PLAYSTATE_PLAYING=3) [slot 0]
        a.adrpToPage(9, currentVAddr: curVAddr(), targetPageVAddr: 0x4000)
        a.ldr64(0, 9, 0x380)
        a.movz32(1, 3)
        a.ldr64(16, 0, 0); a.ldr64(16, 16, 0); a.blr(16)

        a.mark("sl_done")
        a.ldp64(29, 30, 31, 0)
        a.add64Imm(31, 31, 32)
        a.ret()

        let textBytes = a.finalize()
        precondition(0x1000 + textBytes.count < 0x2000)
        writeBytes(0x1000, textBytes)

        // 4-entry ELF64 Section Header Table at 0x0E00 so map_library scopes L->code strictly to .text
        func writeShdr(_ idx: Int, type: UInt32, flags: UInt64, addr: UInt64, off: UInt64, size: UInt64, align: UInt64) {
            let p = 0x0E00 + idx * 64
            writeU32(p + 0, 0)       // sh_name
            writeU32(p + 4, type)    // sh_type
            writeU64(p + 8, flags)   // sh_flags
            writeU64(p + 16, addr)   // sh_addr
            writeU64(p + 24, off)    // sh_offset
            writeU64(p + 32, size)   // sh_size
            writeU32(p + 40, 0)      // sh_link
            writeU32(p + 44, 0)      // sh_info
            writeU64(p + 48, align)  // sh_addralign
            writeU64(p + 56, 0)      // sh_entsize
        }
        let textLen = UInt64(textBytes.count)
        writeShdr(0, type: 0, flags: 0, addr: 0, off: 0, size: 0, align: 0)
        writeShdr(1, type: 1, flags: 2, addr: 0x0000, off: 0x0000, size: 0x1000, align: 16)
        writeShdr(2, type: 1, flags: 6, addr: 0x1000, off: 0x1000, size: textLen, align: 16)
        writeShdr(3, type: 1, flags: 2, addr: 0x1000 + textLen, off: 0x1000 + textLen, size: 0x4000 - (0x1000 + textLen), align: 16)
        return elf
    }

    private static func buildMinimalDEX035() -> Data {
        func appendLE16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendLE32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
        }
        func appendULEB128(_ d: inout Data, _ value: UInt32) {
            var v = value
            repeat {
                var b = UInt8(v & 0x7F)
                v >>= 7
                if v != 0 { b |= 0x80 }
                d.append(b)
            } while v != 0
        }
        func pad4(_ d: inout Data) {
            while (d.count % 4) != 0 { d.append(0) }
        }

        let strings = [
            "<init>",
            "Landroid/graphics/Canvas;",
            "Landroid/view/View;",
            "Lcom/galnexus/test/DemoView;",
            "V",
            "VL",
            "onDraw"
        ]
        let typeStringIdxs: [UInt32] = [1, 2, 3, 4] // Canvas=0, View=1, DemoView=2, V=3

        let headerSize = 0x70
        let strIdsOff = headerSize
        let typeIdsOff = strIdsOff + strings.count * 4
        let protoIdsOff = typeIdsOff + typeStringIdxs.count * 4
        let methodIdsOff = protoIdsOff + 2 * 12
        let classDefsOff = methodIdsOff + 2 * 8
        let dataOff = classDefsOff + 1 * 32

        var body = Data(repeating: 0, count: dataOff)
        func setLE32(_ off: Int, _ v: UInt32) {
            body[off + 0] = UInt8(v & 0xFF); body[off + 1] = UInt8((v >> 8) & 0xFF)
            body[off + 2] = UInt8((v >> 16) & 0xFF); body[off + 3] = UInt8((v >> 24) & 0xFF)
        }

        // Data section: string_data_items
        var stringDataOffs = [UInt32]()
        for s in strings {
            stringDataOffs.append(UInt32(body.count))
            let utf = Array(s.utf8)
            appendULEB128(&body, UInt32(utf.count))
            body.append(contentsOf: utf)
            body.append(0)
        }

        // proto 1 param type_list: (Landroid/graphics/Canvas;)
        pad4(&body)
        let typeListOff = UInt32(body.count)
        appendLE32(&body, 1) // size
        appendLE16(&body, 0) // type_idx 0 (Canvas)
        pad4(&body)

        // code_item for <init>()V: return-void
        let codeInitOff = UInt32(body.count)
        appendLE16(&body, 1); appendLE16(&body, 1); appendLE16(&body, 0); appendLE16(&body, 0)
        appendLE32(&body, 0); appendLE32(&body, 1)
        appendLE16(&body, 0x000E) // return-void
        pad4(&body)

        // code_item for onDraw(Canvas)V: const/4 v0, 0; return-void
        let codeOnDrawOff = UInt32(body.count)
        appendLE16(&body, 2); appendLE16(&body, 2); appendLE16(&body, 0); appendLE16(&body, 0)
        appendLE32(&body, 0); appendLE32(&body, 2)
        appendLE16(&body, 0x0012) // const/4 v0, 0
        appendLE16(&body, 0x000E) // return-void
        pad4(&body)

        // class_data_item for DemoView
        let classDataOff = UInt32(body.count)
        appendULEB128(&body, 0) // static_fields_size
        appendULEB128(&body, 0) // instance_fields_size
        appendULEB128(&body, 1) // direct_methods_size
        appendULEB128(&body, 1) // virtual_methods_size
        // direct method 0: method_idx=0 (<init>), ACC_PUBLIC|ACC_CONSTRUCTOR=0x10001
        appendULEB128(&body, 0)
        appendULEB128(&body, 0x10001)
        appendULEB128(&body, codeInitOff)
        // virtual method 0: diff=1 (method_idx=1 onDraw), ACC_PUBLIC=1
        appendULEB128(&body, 1)
        appendULEB128(&body, 1)
        appendULEB128(&body, codeOnDrawOff)

        pad4(&body)
        let mapOff = UInt32(body.count)
        // map_list (8 items)
        appendLE32(&body, 8)
        let mapItems: [(UInt16, UInt32, UInt32)] = [
            (0x0000, 1, 0),
            (0x0001, UInt32(strings.count), UInt32(strIdsOff)),
            (0x0002, UInt32(typeStringIdxs.count), UInt32(typeIdsOff)),
            (0x0003, 2, UInt32(protoIdsOff)),
            (0x0005, 2, UInt32(methodIdsOff)),
            (0x0006, 1, UInt32(classDefsOff)),
            (0x1001, 1, typeListOff),
            (0x1000, 1, mapOff)
        ]
        for item in mapItems {
            appendLE16(&body, item.0); appendLE16(&body, 0)
            appendLE32(&body, item.1); appendLE32(&body, item.2)
        }

        // Fill string_ids, type_ids, proto_ids, method_ids, class_defs
        for (i, off) in stringDataOffs.enumerated() { setLE32(strIdsOff + i * 4, off) }
        for (i, sidx) in typeStringIdxs.enumerated() { setLE32(typeIdsOff + i * 4, sidx) }

        // proto 0: ()V, proto 1: (Canvas)V
        setLE32(protoIdsOff + 0, 4); setLE32(protoIdsOff + 4, 3); setLE32(protoIdsOff + 8, 0)
        setLE32(protoIdsOff + 12, 5); setLE32(protoIdsOff + 16, 3); setLE32(protoIdsOff + 20, typeListOff)

        // method 0: DemoView.<init>()V
        body[methodIdsOff + 0] = 2; body[methodIdsOff + 1] = 0
        body[methodIdsOff + 2] = 0; body[methodIdsOff + 3] = 0
        setLE32(methodIdsOff + 4, 0)
        // method 1: DemoView.onDraw(Canvas)V
        body[methodIdsOff + 8] = 2; body[methodIdsOff + 9] = 0
        body[methodIdsOff + 10] = 1; body[methodIdsOff + 11] = 0
        setLE32(methodIdsOff + 12, 6)

        // class_def 0: DemoView extends View
        setLE32(classDefsOff + 0, 2)            // class_idx
        setLE32(classDefsOff + 4, 1)            // ACC_PUBLIC
        setLE32(classDefsOff + 8, 1)            // superclass_idx (View)
        setLE32(classDefsOff + 12, 0)
        setLE32(classDefsOff + 16, 0xFFFF_FFFF) // NO_INDEX
        setLE32(classDefsOff + 20, 0)
        setLE32(classDefsOff + 24, classDataOff)
        setLE32(classDefsOff + 28, 0)

        // DEX Header
        let magic = Array("dex\n035\0".utf8)
        for (i, b) in magic.enumerated() { body[i] = b }
        let fileSize = UInt32(body.count)
        setLE32(0x20, fileSize)
        setLE32(0x24, UInt32(headerSize))
        setLE32(0x28, 0x1234_5678)
        setLE32(0x34, mapOff)
        setLE32(0x38, UInt32(strings.count)); setLE32(0x3C, UInt32(strIdsOff))
        setLE32(0x40, UInt32(typeStringIdxs.count)); setLE32(0x44, UInt32(typeIdsOff))
        setLE32(0x48, 2); setLE32(0x4C, UInt32(protoIdsOff))
        setLE32(0x58, 2); setLE32(0x5C, UInt32(methodIdsOff))
        setLE32(0x60, 1); setLE32(0x64, UInt32(classDefsOff))
        setLE32(0x68, fileSize - UInt32(dataOff)); setLE32(0x6C, UInt32(dataOff))

        let sig = sha1Digest(body.subdata(in: 0x20..<body.count))
        for i in 0..<20 { body[0x0C + i] = sig[i] }
        let adler = adler32Checksum(body.subdata(in: 0x0C..<body.count))
        setLE32(0x08, adler)
        return body
    }

    // MARK: - Phase 8b: GalDroidCore ARM32->ARM64 Dynarmic JIT + Husk Pure-C Fallback

    func testPhase8BDynarmicSelftestAnd4GBCodeCacheCap() throws {
        XCTAssertEqual(gal_core_droid_register(), GAL_OK)

        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("GalDroid8BSelf-\(UUID().uuidString)", isDirectory: true)
        let saveDir = tmpRoot.appendingPathComponent("save", isDirectory: true)
        let cacheDir = tmpRoot.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        // 1. JIT active with 48MB cap: Dynarmic self-test runs real A32 code + SVC #0 + BX LR
        let jitBox = DroidCaptureBox()
        var (rcOn, handleOn) = Self.initDroidCore(box: jitBox, saveDir: saveDir, cacheDir: cacheDir, jit: true, limitMB: 48)
        XCTAssertEqual(rcOn, GAL_OK)
        XCTAssertNotNil(handleOn)

        let selfRCOn = "__selftest__".withCString { rootC in
            "utf-8".withCString { encC in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = rootC
                launch.entry_file_path = rootC
                launch.encoding_override = encC
                launch.viewport_width = 640
                launch.viewport_height = 480
                launch.viewport_scale = 1.0
                return gal_core_load_game(handleOn, &launch)
            }
        }
        XCTAssertEqual(selfRCOn, GAL_OK, "Dynarmic JIT selftest failed: logs=\(jitBox.logMessages)")
        let onLogs = jitBox.logMessages.joined(separator: "\n")
        XCTAssertTrue(onLogs.contains("GalDroidCore selftest:"), "Missing selftest summary: \(onLogs)")
        XCTAssertTrue(onLogs.contains("MoltenVK=ready"), "Expected MoltenVK=ready: \(onLogs)")
        XCTAssertTrue(onLogs.contains("Dynarmic=JIT(48MB)"), "Expected Dynarmic=JIT(48MB): \(onLogs)")
        XCTAssertTrue(onLogs.contains("JIT=on (48MB)"), "Expected JIT=on (48MB): \(onLogs)")

        var surf = gal_video_surface_t()
        XCTAssertEqual(gal_core_get_video_surface(handleOn, &surf), GAL_OK)
        XCTAssertEqual(surf.backend, GAL_SURFACE_BACKEND_SOFTWARE_BUFFER)
        XCTAssertNotNil(surf.pixel_buffer)
        gal_core_teardown(&handleOn)
        XCTAssertNil(handleOn)

        // 2. JIT disabled with 32MB cap: skips MAP_JIT and reports pure-C fallback readiness
        let nonJitBox = DroidCaptureBox()
        var (rcOff, handleOff) = Self.initDroidCore(box: nonJitBox, saveDir: saveDir, cacheDir: cacheDir, jit: false, limitMB: 32)
        XCTAssertEqual(rcOff, GAL_OK)
        XCTAssertNotNil(handleOff)

        let selfRCOff = "__selftest__".withCString { rootC in
            "utf-8".withCString { encC in
                var launch = gal_game_launch_params_t()
                launch.game_root_path = rootC
                launch.entry_file_path = rootC
                launch.encoding_override = encC
                launch.viewport_width = 320
                launch.viewport_height = 240
                launch.viewport_scale = 1.0
                return gal_core_load_game(handleOff, &launch)
            }
        }
        XCTAssertEqual(selfRCOff, GAL_OK, "Dynarmic non-JIT fallback selftest failed: logs=\(nonJitBox.logMessages)")
        let offLogs = nonJitBox.logMessages.joined(separator: "\n")
        XCTAssertTrue(offLogs.contains("Dynarmic=off(Pure-C A32 fallback cap=32MB)"), "Expected Pure-C A32 fallback status: \(offLogs)")
        XCTAssertTrue(offLogs.contains("JIT=off (32MB)"), "Expected JIT=off (32MB): \(offLogs)")
        gal_core_teardown(&handleOff)
        XCTAssertNil(handleOff)
    }

    func testPhase8B32BitAPKDetectionAndTier1HijackPriority() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("GalDroid8BHijack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let xp3Magic = Data([0x58, 0x50, 0x33, 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01, 0x00])
        let dummyELF32 = Data([0x7F, 0x45, 0x4C, 0x46, 1, 1, 1, 0])
        let dummyManifest = Data("<manifest package=\"io.galnexus.arm32\"/>".utf8)

        // Pure 32-bit armeabi-v7a APKs route to GalDroidCore (Tier 3)
        let tier3Specs: [(String, [(String, Data)], EngineType)] = [
            ("arm32_ndk.apk", [("AndroidManifest.xml", dummyManifest), ("lib/armeabi-v7a/libgal32demo.so", dummyELF32)], .androidNativeAPK),
            ("arm32_unity.apk", [("AndroidManifest.xml", dummyManifest), ("lib/armeabi-v7a/libunity.so", dummyELF32)], .androidUnity),
            ("arm32_godot.apk", [("AndroidManifest.xml", dummyManifest), ("lib/armeabi-v7a/libgodot_android.so", dummyELF32)], .androidGodot)
        ]
        for (name, entries, expectedEngine) in tier3Specs {
            let url = tmpDir.appendingPathComponent(name)
            try Self.buildStoredZIP(entries: entries).write(to: url)
            let det = EngineDetector.detect(at: url)
            XCTAssertEqual(det.engine, expectedEngine, "Expected \(name) -> \(expectedEngine), got \(det.engine)")
            XCTAssertFalse(det.isAPKHijack)
            XCTAssertEqual(det.engine.defaultCoreID, "galnexus.droid")
            XCTAssertEqual(det.engine.camp, .tier3Android)
        }

        // 32-bit APK bundling Tier 1 engine resources STILL gets hijacked to Tier 1 native core
        let hijackSpecs: [(String, [(String, Data)], EngineType)] = [
            ("arm32_krkr.apk", [("AndroidManifest.xml", dummyManifest), ("lib/armeabi-v7a/libmain.so", dummyELF32), ("assets/startup.tjs", Data("// krkr".utf8)), ("assets/data.xp3", xp3Magic)], .kirikiri2),
            ("arm32_ons.apk", [("AndroidManifest.xml", dummyManifest), ("lib/armeabi-v7a/libSDL2.so", dummyELF32), ("assets/nscript.dat", Data(repeating: 0x20, count: 64))], .onscripter)
        ]
        for (name, entries, expectedEngine) in hijackSpecs {
            let url = tmpDir.appendingPathComponent(name)
            try Self.buildStoredZIP(entries: entries).write(to: url)
            let det = EngineDetector.detect(at: url)
            XCTAssertEqual(det.engine, expectedEngine, "Expected \(name) Tier 1 hijack -> \(expectedEngine), got \(det.engine)")
            XCTAssertTrue(det.isAPKHijack)
            XCTAssertNotEqual(det.engine.defaultCoreID, "galnexus.droid")
        }
    }

    func testPhase8BDynarmicJITAndNonJITFallbackConsistency() throws {
        XCTAssertEqual(gal_core_droid_register(), GAL_OK)

        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("GalDroid8BNDK32-\(UUID().uuidString)", isDirectory: true)
        let gameDir = tmpRoot.appendingPathComponent("game", isDirectory: true)
        let saveDir = tmpRoot.appendingPathComponent("save", isDirectory: true)
        let cacheDir = tmpRoot.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let apkURL = gameDir.appendingPathComponent("arm32_demo.apk")
        let elf32SO = Self.buildAndroidNDKDemoELF32()
        let apkData = Self.buildStoredZIP(entries: [
            ("AndroidManifest.xml", Data("<manifest package=\"io.galnexus.ndk32demo\"/>".utf8)),
            ("lib/armeabi-v7a/libgal32demo.so", elf32SO)
        ])
        try apkData.write(to: apkURL)

        let det = EngineDetector.detect(at: apkURL)
        XCTAssertEqual(det.engine, .androidNativeAPK)
        XCTAssertFalse(det.isAPKHijack)
        XCTAssertEqual(det.engine.defaultCoreID, "galnexus.droid")

        for useJIT in [true, false] {
            let box = DroidCaptureBox()
            var (createRC, handle) = Self.initDroidCore(
                box: box,
                saveDir: saveDir,
                cacheDir: cacheDir,
                jit: useJIT,
                limitMB: useJIT ? 48 : 32
            )
            XCTAssertEqual(createRC, GAL_OK)
            XCTAssertNotNil(handle)

            let loadRC = gameDir.path.withCString { rootC in
                apkURL.path.withCString { entryC in
                    "utf-8".withCString { encC in
                        var launch = gal_game_launch_params_t()
                        launch.game_root_path = rootC
                        launch.entry_file_path = entryC
                        launch.encoding_override = encC
                        launch.viewport_width = 240
                        launch.viewport_height = 160
                        launch.viewport_scale = 1.0
                        return gal_core_load_game(handle, &launch)
                    }
                }
            }
            let loadErr = gal_core_get_last_error(handle).map { String(cString: $0) } ?? "<nil>"
            XCTAssertEqual(loadRC, GAL_OK, "ARM32 APK load failed (useJIT=\(useJIT)): \(loadErr) logs=\(box.logMessages)")

            // 1. Wait for initial crimson ANativeWindow fill: RGBA(0xE0, 0x20, 0x40, 0xFF)
            var sawCrimson = false
            for _ in 0..<250 {
                XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)
                var surf = gal_video_surface_t()
                if gal_core_get_video_surface(handle, &surf) == GAL_OK,
                   surf.backend == GAL_SURFACE_BACKEND_SOFTWARE_BUFFER,
                   let px = surf.pixel_buffer {
                    let b = px.assumingMemoryBound(to: UInt8.self)
                    if b[0] == 0xE0 && b[1] == 0x20 && b[2] == 0x40 && b[3] == 0xFF {
                        sawCrimson = true
                        break
                    }
                }
                usleep(10_000)
            }
            XCTAssertTrue(sawCrimson, "Expected ARM32 ANativeWindow crimson frame (useJIT=\(useJIT)); logs=\(box.logMessages)")

            let joinedInit = box.logMessages.joined(separator: "\n")
            if useJIT {
                XCTAssertTrue(joinedInit.contains("Dynarmic ARM32->ARM64 JIT active"), "Expected Dynarmic active log: \(joinedInit)")
            } else {
                XCTAssertTrue(joinedInit.contains("Husk Pure-C ARM32 interpreter fallback"), "Expected Pure-C fallback log: \(joinedInit)")
            }
            XCTAssertTrue(joinedInit.contains("ARM32 NDK svc+getpid OK"), "Expected ARM32 SVC #0 __NR_getpid verification log (useJIT=\(useJIT)): \(joinedInit)")

            // 2. Verify AAudio 48kHz stereo non-zero waveform generated by ARM32 callback
            var peakAudio: Float = 0.0
            var pcm = [Float](repeating: 0.0, count: 512 * 2)
            for _ in 0..<120 {
                let frames = pcm.withUnsafeMutableBufferPointer { buf in
                    gal_core_audio_callback(handle, buf.baseAddress, 512, 48000, 2)
                }
                for s in pcm.prefix(Int(frames) * 2) {
                    XCTAssertFalse(s.isNaN)
                    let a = abs(s)
                    if a > peakAudio { peakAudio = a }
                }
                if peakAudio > 0.05 { break }
                usleep(10_000)
            }
            XCTAssertGreaterThan(peakAudio, 0.05, "Expected audible ARM32 AAudio waveform (useJIT=\(useJIT)); logs=\(box.logMessages)")

            // 3. Inject pointer down/up -> ARM32 AInputQueue looper callback repaints cyan RGBA(0x20, 0xE0, 0xF0, 0xFF)
            var downEvt = gal_input_event_t()
            downEvt.type = GAL_INPUT_POINTER_DOWN
            downEvt.x = 0.5
            downEvt.y = 0.5
            downEvt.pointer_id = 0
            XCTAssertEqual(gal_core_send_input(handle, &downEvt), GAL_OK)

            var upEvt = gal_input_event_t()
            upEvt.type = GAL_INPUT_POINTER_UP
            upEvt.x = 0.5
            upEvt.y = 0.5
            upEvt.pointer_id = 0
            XCTAssertEqual(gal_core_send_input(handle, &upEvt), GAL_OK)

            var sawCyan = false
            for _ in 0..<250 {
                XCTAssertEqual(gal_core_frame_step(handle, 0.016), GAL_OK)
                var surf = gal_video_surface_t()
                if gal_core_get_video_surface(handle, &surf) == GAL_OK,
                   surf.backend == GAL_SURFACE_BACKEND_SOFTWARE_BUFFER,
                   let px = surf.pixel_buffer {
                    let b = px.assumingMemoryBound(to: UInt8.self)
                    if b[0] == 0x20 && b[1] == 0xE0 && b[2] == 0xF0 && b[3] == 0xFF {
                        sawCyan = true
                        break
                    }
                }
                usleep(10_000)
            }
            XCTAssertTrue(sawCyan, "Expected ARM32 AInputQueue touch repaint to cyan (useJIT=\(useJIT)); logs=\(box.logMessages)")
            XCTAssertTrue(box.logMessages.joined(separator: "\n").contains("ARM32 NDK touch->cyan"))

            // 4. 4GB RAM ceiling check (< 1.3 GB)
            var vmInfo = task_vm_info_data_t()
            var infoCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
            let kernRC = withUnsafeMutablePointer(to: &vmInfo) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { intPtr in
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &infoCount)
                }
            }
            XCTAssertEqual(kernRC, KERN_SUCCESS)
            XCTAssertLessThan(vmInfo.phys_footprint, 1_300 * 1024 * 1024, "GalDroidCore 32-bit mode exceeded 1.3GB RAM ceiling (useJIT=\(useJIT))")

            gal_core_teardown(&handle)
            XCTAssertNil(handle)
        }
    }

    // MARK: - Self-contained ARMv7-A ELF32 Builder for Phase 8b Tier 3 Tests

    private final class ARM32Asm {
        var words: [UInt32] = []
        var labels: [String: Int] = [:]
        var fixups: [(index: Int, label: String, cond: UInt32, link: Bool)] = []
        let baseVAddr: UInt32

        init(baseVAddr: UInt32) { self.baseVAddr = baseVAddr }
        var curVAddr: UInt32 { baseVAddr + UInt32(words.count * 4) }

        func mark(_ label: String) { labels[label] = words.count }
        func emit(_ insn: UInt32) { words.append(insn) }

        func push(_ mask: UInt16) { emit(0xE92D_0000 | UInt32(mask)) }
        func pop(_ mask: UInt16) { emit(0xE8BD_0000 | UInt32(mask)) }
        func movReg(_ rd: UInt32, _ rm: UInt32) { emit(0xE1A0_0000 | (rd << 12) | rm) }
        func movImm(_ rd: UInt32, _ imm8: UInt8) { emit(0xE3A0_0000 | (rd << 12) | UInt32(imm8)) }
        func movw(_ rd: UInt32, _ imm16: UInt16) {
            let v = UInt32(imm16)
            emit(0xE300_0000 | (((v >> 12) & 0xF) << 16) | (rd << 12) | (v & 0xFFF))
        }
        func movt(_ rd: UInt32, _ imm16: UInt16) {
            let v = UInt32(imm16)
            emit(0xE340_0000 | (((v >> 12) & 0xF) << 16) | (rd << 12) | (v & 0xFFF))
        }
        func addImm(_ rd: UInt32, _ rn: UInt32, _ imm12: UInt32) {
            if imm12 <= 0xFF {
                emit(0xE280_0000 | (rn << 16) | (rd << 12) | imm12)
            } else {
                // Use shifted imm8 or load helper via R12 scratch: only called with small aligned <= 0x220 constants
                precondition((imm12 & 0x3) == 0 && (imm12 >> 2) <= 0xFF, "Unsupported addImm \(imm12)")
                emit(0xE280_0F00 | (rn << 16) | (rd << 12) | (imm12 >> 2))
            }
        }
        func subImm(_ rd: UInt32, _ rn: UInt32, _ imm8: UInt8) {
            emit(0xE240_0000 | (rn << 16) | (rd << 12) | UInt32(imm8))
        }
        func addReg(_ rd: UInt32, _ rn: UInt32, _ rm: UInt32) {
            emit(0xE080_0000 | (rn << 16) | (rd << 12) | rm)
        }
        func cmpImm(_ rn: UInt32, _ imm8: UInt8) { emit(0xE350_0000 | (rn << 16) | UInt32(imm8)) }
        func cmpReg(_ rn: UInt32, _ rm: UInt32) { emit(0xE150_0000 | (rn << 16) | rm) }
        func tstImm(_ rn: UInt32, _ imm8: UInt8) { emit(0xE310_0000 | (rn << 16) | UInt32(imm8)) }
        func ldr(_ rt: UInt32, _ rn: UInt32, _ off12: UInt32) {
            emit(0xE590_0000 | (rn << 16) | (rt << 12) | (off12 & 0xFFF))
        }
        func str(_ rt: UInt32, _ rn: UInt32, _ off12: UInt32) {
            emit(0xE580_0000 | (rn << 16) | (rt << 12) | (off12 & 0xFFF))
        }
        func svc(_ imm24: UInt32 = 0) { emit(0xEF00_0000 | (imm24 & 0x00FF_FFFF)) }
        func bx(_ rm: UInt32) { emit(0xE12F_FF10 | rm) }
        func blx(_ rm: UInt32) { emit(0xE12F_FF30 | rm) }

        func b(_ label: String) { fixups.append((words.count, label, 0xE, false)); emit(0xEA00_0000) }
        func bl(_ label: String) { fixups.append((words.count, label, 0xE, true)); emit(0xEB00_0000) }
        func bCond(_ cond: UInt32, _ label: String) { fixups.append((words.count, label, cond, false)); emit((cond << 28) | 0x0A00_0000) }

        func setDataBaseR9(_ dataBaseVAddr: UInt32) {
            let here = curVAddr
            let pcAtAdd = here + 16 // movw(+0), movt(+4), add pc(+8 -> pc=here+16)
            let delta = UInt32(bitPattern: Int32(bitPattern: dataBaseVAddr) &- Int32(bitPattern: pcAtAdd))
            movw(9, UInt16(delta & 0xFFFF))
            movt(9, UInt16((delta >> 16) & 0xFFFF))
            addReg(9, 15, 9)
        }

        func finalize() -> Data {
            var copy = words
            for f in fixups {
                guard let dst = labels[f.label] else { fatalError("Missing ARM32 label \(f.label)") }
                let diffWords = dst - (f.index + 2)
                let imm24 = UInt32(bitPattern: Int32(diffWords)) & 0x00FF_FFFF
                let opcode: UInt32 = f.link ? 0x0B00_0000 : 0x0A00_0000
                copy[f.index] = (f.cond << 28) | opcode | imm24
            }
            var out = Data(capacity: copy.count * 4)
            for w in copy {
                out.append(UInt8(w & 0xFF))
                out.append(UInt8((w >> 8) & 0xFF))
                out.append(UInt8((w >> 16) & 0xFF))
                out.append(UInt8((w >> 24) & 0xFF))
            }
            return out
        }
    }

    private static func buildAndroidNDKDemoELF32() -> Data {
        let codeVAddr: UInt32 = 0x1000
        let dataVAddr: UInt32 = 0x2000

        let a = ARM32Asm(baseVAddr: codeVAddr)

        // Mask bits: R0..R12 + LR(14) + PC(15)
        // 1. ANativeActivity_onCreate(r0 = na, r1 = savedState, r2 = savedStateSize)
        a.mark("ANativeActivity_onCreate")
        a.push(0x42B0) // {R4, R5, R7, R9, LR}
        a.movReg(4, 0)
        a.setDataBaseR9(dataVAddr)
        a.ldr(5, 4, 0)       // cb32_va = na->callbacks
        a.ldr(0, 9, 0x8C); a.str(0, 5, 28) // onNativeWindowCreated
        a.ldr(0, 9, 0x90); a.str(0, 5, 44) // onInputQueueCreated
        a.ldr(0, 9, 0x94); a.str(0, 5, 20) // onDestroy

        // Exercise Linux ARM32 EABI SVC #0 with __NR_getpid (r7 = 20)
        a.movImm(7, 20)
        a.movImm(0, 0)
        a.svc(0)
        a.cmpImm(0, 0)
        a.bCond(13, "skip_svc_log") // LE if pid <= 0
        a.movImm(0, 4)
        a.ldr(1, 9, 0x80) // "GalDemo32"
        a.ldr(2, 9, 0x84) // "ARM32 NDK svc+getpid OK"
        a.ldr(12, 9, 0x00); a.blx(12) // __android_log_write
        a.mark("skip_svc_log")

        // Create, configure & start 48kHz stereo I16 AAudio stream
        a.addImm(0, 9, 0x20C) // &g_aaBuilder
        a.ldr(12, 9, 0x1C); a.blx(12) // AAudio_createStreamBuilder
        a.cmpImm(0, 0)
        a.bCond(1, "aa_done") // NE
        a.ldr(5, 9, 0x20C)
        a.movReg(0, 5); a.movImm(1, 1); a.ldr(12, 9, 0x20); a.blx(12) // setFormat(I16=1)
        a.movReg(0, 5); a.movw(1, 48000); a.ldr(12, 9, 0x24); a.blx(12) // setSampleRate(48000)
        a.movReg(0, 5); a.movImm(1, 2); a.ldr(12, 9, 0x28); a.blx(12) // setChannelCount(2)
        a.movReg(0, 5); a.ldr(1, 9, 0x9C); a.movImm(2, 0); a.ldr(12, 9, 0x2C); a.blx(12) // setDataCallback
        a.movReg(0, 5); a.addImm(1, 9, 0x210); a.ldr(12, 9, 0x30); a.blx(12) // openStream
        a.cmpImm(0, 0)
        a.bCond(1, "aa_done") // NE
        a.ldr(0, 9, 0x210); a.ldr(12, 9, 0x34); a.blx(12) // requestStart
        a.mark("aa_done")
        a.pop(0x82B0) // {R4, R5, R7, R9, PC}

        // 2. onNativeWindowCreated(r0 = na, r1 = win)
        a.mark("onNativeWindowCreated")
        a.push(0x4210) // {R4, R9, LR}
        a.setDataBaseR9(dataVAddr)
        a.str(1, 9, 0x200) // g_window
        a.movReg(0, 1)
        a.movw(1, 0x20E0); a.movt(1, 0xFF40) // crimson RGBA(0xE0, 0x20, 0x40, 0xFF)
        a.bl("fill_window")
        a.pop(0x8210)

        // 3. onInputQueueCreated(r0 = na, r1 = queue)
        a.mark("onInputQueueCreated")
        a.push(0x4230) // {R4, R5, R9, LR}
        a.setDataBaseR9(dataVAddr)
        a.str(1, 9, 0x204) // g_inputQueue
        a.ldr(12, 9, 0x0C); a.blx(12) // ALooper_forThread
        a.movReg(1, 0)
        a.ldr(0, 9, 0x204)
        a.movImm(2, 1)
        a.ldr(3, 9, 0x98) // input_cb
        a.subImm(13, 13, 8)
        a.movImm(5, 0)
        a.str(5, 13, 0) // 5th arg data = NULL
        a.ldr(12, 9, 0x10); a.blx(12) // AInputQueue_attachLooper
        a.addImm(13, 13, 8)
        a.pop(0x8230)

        // 4. input_cb(r0 = fd, r1 = events, r2 = data) -> int 1
        a.mark("input_cb")
        a.push(0x4230) // {R4, R5, R9, LR}
        a.setDataBaseR9(dataVAddr)
        a.ldr(4, 9, 0x204)
        a.cmpImm(4, 0)
        a.bCond(0, "input_done") // EQ
        a.mark("input_loop")
        a.movReg(0, 4); a.addImm(1, 9, 0x208); a.ldr(12, 9, 0x14); a.blx(12) // getEvent
        a.cmpImm(0, 0)
        a.bCond(11, "input_done") // LT
        a.movReg(0, 4); a.ldr(1, 9, 0x208); a.movImm(2, 1); a.ldr(12, 9, 0x18); a.blx(12) // finishEvent
        a.movImm(0, 4); a.ldr(1, 9, 0x80); a.ldr(2, 9, 0x88); a.ldr(12, 9, 0x00); a.blx(12) // log "ARM32 NDK touch->cyan"
        a.ldr(0, 9, 0x200)
        a.movw(1, 0xE020); a.movt(1, 0xFFF0) // cyan RGBA(0x20, 0xE0, 0xF0, 0xFF)
        a.bl("fill_window")
        a.b("input_loop")
        a.mark("input_done")
        a.movImm(0, 1)
        a.pop(0x8230)

        // 5. fill_window(r0 = window, r1 = colorRGBA)
        a.mark("fill_window")
        a.push(0x47F0) // {R4..R10, LR}
        a.setDataBaseR9(dataVAddr)
        a.movReg(4, 0)
        a.movReg(5, 1)
        a.cmpImm(4, 0)
        a.bCond(0, "fw_done")
        a.movReg(0, 4); a.addImm(1, 9, 0x220); a.movImm(2, 0); a.ldr(12, 9, 0x04); a.blx(12) // lock
        a.cmpImm(0, 0)
        a.bCond(1, "fw_done") // NE
        a.ldr(6, 9, 0x220) // width
        a.ldr(7, 9, 0x224) // height
        a.ldr(8, 9, 0x228) // stride
        a.ldr(10, 9, 0x230) // bits_va
        a.cmpImm(10, 0)
        a.bCond(0, "fw_unlock")
        a.addReg(8, 8, 8); a.addReg(8, 8, 8) // R8 = stride * 4 bytes
        a.movImm(2, 0) // y = 0
        a.mark("fw_row")
        a.cmpReg(2, 7)
        a.bCond(10, "fw_unlock") // GE
        a.movReg(3, 10)
        a.movReg(11, 6)
        a.mark("fw_col")
        a.cmpImm(11, 0)
        a.bCond(0, "fw_next_row")
        a.str(5, 3, 0)
        a.addImm(3, 3, 4)
        a.subImm(11, 11, 1)
        a.b("fw_col")
        a.mark("fw_next_row")
        a.addReg(10, 10, 8)
        a.addImm(2, 2, 1)
        a.b("fw_row")
        a.mark("fw_unlock")
        a.movReg(0, 4); a.ldr(12, 9, 0x08); a.blx(12) // unlockAndPost
        a.mark("fw_done")
        a.pop(0x87F0) // {R4..R10, PC}

        // 6. aaudio_cb(r0 = stream, r1 = ud, r2 = pcm, r3 = numFrames) -> 0 (continue)
        a.mark("aaudio_cb")
        a.push(0x4030) // {R4, R5, LR}
        a.movImm(4, 0)
        a.mark("aa_loop")
        a.cmpReg(4, 3)
        a.bCond(10, "aa_cb_done") // GE
        a.tstImm(4, 32)
        a.bCond(1, "aa_neg") // NE -> phase 1 negative
        a.movw(5, 0x2EE0); a.movt(5, 0x2EE0) // +12000 L/R
        a.b("aa_store")
        a.mark("aa_neg")
        a.movw(5, 0xD120); a.movt(5, 0xD120) // -12000 L/R
        a.mark("aa_store")
        a.str(5, 2, 0)
        a.addImm(2, 2, 4)
        a.addImm(4, 4, 1)
        a.b("aa_loop")
        a.mark("aa_cb_done")
        a.movImm(0, 0)
        a.pop(0x8030) // {R4, R5, PC}

        // 7. onDestroy(r0 = na)
        a.mark("onDestroy")
        a.push(0x4210) // {R4, R9, LR}
        a.setDataBaseR9(dataVAddr)
        a.ldr(4, 9, 0x210)
        a.cmpImm(4, 0)
        a.bCond(0, "od_done")
        a.movReg(0, 4); a.ldr(12, 9, 0x38); a.blx(12) // AAudioStream_requestStop
        a.movReg(0, 4); a.ldr(12, 9, 0x3C); a.blx(12) // AAudioStream_close
        a.movImm(0, 0); a.str(0, 9, 0x210)
        a.mark("od_done")
        a.pop(0x8210)

        let codeBytes = a.finalize()
        func labelVA(_ name: String) -> UInt32 { codeVAddr + UInt32(a.labels[name]! * 4) }

        let importedNames = [
            "__android_log_write",              // GOT 0x00
            "ANativeWindow_lock",               // GOT 0x04
            "ANativeWindow_unlockAndPost",      // GOT 0x08
            "ALooper_forThread",                // GOT 0x0C
            "AInputQueue_attachLooper",         // GOT 0x10
            "AInputQueue_getEvent",             // GOT 0x14
            "AInputQueue_finishEvent",          // GOT 0x18
            "AAudio_createStreamBuilder",       // GOT 0x1C
            "AAudioStreamBuilder_setFormat",    // GOT 0x20
            "AAudioStreamBuilder_setSampleRate",// GOT 0x24
            "AAudioStreamBuilder_setChannelCount",// GOT 0x28
            "AAudioStreamBuilder_setDataCallback",// GOT 0x2C
            "AAudioStreamBuilder_openStream",   // GOT 0x30
            "AAudioStream_requestStart",        // GOT 0x34
            "AAudioStream_requestStop",         // GOT 0x38
            "AAudioStream_close"                // GOT 0x3C
        ]
        let onCreateSymName = "ANativeActivity_onCreate"

        // Lay out .dynstr, .dynsym, .hash, .rel.dyn, .dynamic above 0x2400 inside PT_LOAD 0
        var strtab = Data([0])
        var importStrOffs = [UInt32]()
        for nm in importedNames {
            importStrOffs.append(UInt32(strtab.count))
            strtab.append(contentsOf: nm.utf8); strtab.append(0)
        }
        let onCreateStrOff = UInt32(strtab.count)
        strtab.append(contentsOf: onCreateSymName.utf8); strtab.append(0)

        let totalSyms = 1 + importedNames.count + 1
        let onCreateSymIdx = totalSyms - 1

        var elf = Data(repeating: 0, count: 0x3000)
        func putLE16(_ off: Int, _ v: UInt16) {
            elf[off] = UInt8(v & 0xFF); elf[off + 1] = UInt8((v >> 8) & 0xFF)
        }
        func putLE32(_ off: Int, _ v: UInt32) {
            elf[off] = UInt8(v & 0xFF); elf[off + 1] = UInt8((v >> 8) & 0xFF)
            elf[off + 2] = UInt8((v >> 16) & 0xFF); elf[off + 3] = UInt8((v >> 24) & 0xFF)
        }
        func putData(_ off: Int, _ d: Data) { elf.replaceSubrange(off..<(off + d.count), with: d) }
        func putCStr(_ off: Int, _ s: String) {
            let b = Array(s.utf8) + [0]
            elf.replaceSubrange(off..<(off + b.count), with: b)
        }

        // Write .text
        precondition(codeVAddr + UInt32(codeBytes.count) <= dataVAddr, "ARM32 code overran dataVAddr")
        putData(Int(codeVAddr), codeBytes)

        // Write constant strings & R_ARM_RELATIVE pointer slots
        putCStr(Int(dataVAddr + 0x100), "GalDemo32")
        putCStr(Int(dataVAddr + 0x110), "ARM32 NDK svc+getpid OK")
        putCStr(Int(dataVAddr + 0x130), "ARM32 NDK touch->cyan")

        let relSlots: [(off: UInt32, target: UInt32)] = [
            (dataVAddr + 0x80, dataVAddr + 0x100),
            (dataVAddr + 0x84, dataVAddr + 0x110),
            (dataVAddr + 0x88, dataVAddr + 0x130),
            (dataVAddr + 0x8C, labelVA("onNativeWindowCreated")),
            (dataVAddr + 0x90, labelVA("onInputQueueCreated")),
            (dataVAddr + 0x94, labelVA("onDestroy")),
            (dataVAddr + 0x98, labelVA("input_cb")),
            (dataVAddr + 0x9C, labelVA("aaudio_cb"))
        ]
        for s in relSlots { putLE32(Int(s.off), s.target) }

        // .dynstr at 0x2400
        let strtabOff = 0x2400
        putData(strtabOff, strtab)

        // .hash at 0x2600 (nbucket=1, nchain=totalSyms)
        let hashOff = 0x2600
        putLE32(hashOff + 0, 1)
        putLE32(hashOff + 4, UInt32(totalSyms))

        // .dynsym at 0x2640 (16B each)
        let symtabOff = 0x2640
        for (i, soff) in importStrOffs.enumerated() {
            let e = symtabOff + (i + 1) * 16
            putLE32(e + 0, soff)
            elf[e + 12] = 0x12 // STB_GLOBAL | STT_FUNC
            putLE16(e + 14, 0) // SHN_UNDEF
        }
        let expSym = symtabOff + onCreateSymIdx * 16
        putLE32(expSym + 0, onCreateStrOff)
        putLE32(expSym + 4, labelVA("ANativeActivity_onCreate"))
        elf[expSym + 12] = 0x12
        putLE16(expSym + 14, 1)

        // .rel.dyn at 0x2840 (8B each: off, info)
        let relOff = 0x2840
        var relCursor = relOff
        for i in 0..<importedNames.count {
            putLE32(relCursor + 0, dataVAddr + UInt32(i * 4))
            putLE32(relCursor + 4, (UInt32(i + 1) << 8) | 21) // R_ARM_GLOB_DAT
            relCursor += 8
        }
        for s in relSlots {
            putLE32(relCursor + 0, s.off)
            putLE32(relCursor + 4, 23) // R_ARM_RELATIVE
            relCursor += 8
        }
        let relSize = UInt32(relCursor - relOff)

        // .dynamic at 0x2A80 (8B each)
        let dynOff = 0x2A80
        let dynEntries: [(UInt32, UInt32)] = [
            (4, UInt32(hashOff)),     // DT_HASH
            (5, UInt32(strtabOff)),   // DT_STRTAB
            (6, UInt32(symtabOff)),   // DT_SYMTAB
            (11, 16),                 // DT_SYMENT
            (17, UInt32(relOff)),     // DT_REL
            (18, relSize),            // DT_RELSZ
            (0, 0)                    // DT_NULL
        ]
        for (i, d) in dynEntries.enumerated() {
            putLE32(dynOff + i * 8 + 0, d.0)
            putLE32(dynOff + i * 8 + 4, d.1)
        }
        let dynSize = UInt32(dynEntries.count * 8)

        // ELF32 Header (52B) + 2 PHDRs (64B)
        let ehMagic: [UInt8] = [0x7F, 0x45, 0x4C, 0x46, 1, 1, 1, 0]
        elf.replaceSubrange(0..<8, with: ehMagic)
        putLE16(16, 3)            // ET_DYN
        putLE16(18, 40)           // EM_ARM
        putLE32(20, 1)            // EV_CURRENT
        putLE32(24, 0)
        putLE32(28, 52)           // e_phoff
        putLE32(36, 0x0500_0000)  // EABI v5
        putLE16(40, 52)           // e_ehsize
        putLE16(42, 32)           // e_phentsize
        putLE16(44, 2)            // e_phnum

        // PHDR 0: PT_LOAD RWE
        let p0 = 52
        putLE32(p0 + 0, 1)
        putLE32(p0 + 4, 0)
        putLE32(p0 + 8, 0)
        putLE32(p0 + 12, 0)
        putLE32(p0 + 16, UInt32(elf.count))
        putLE32(p0 + 20, UInt32(elf.count + 0x1000))
        putLE32(p0 + 24, 7)
        putLE32(p0 + 28, 0x1000)

        // PHDR 1: PT_DYNAMIC RW
        let p1 = 52 + 32
        putLE32(p1 + 0, 2)
        putLE32(p1 + 4, UInt32(dynOff))
        putLE32(p1 + 8, UInt32(dynOff))
        putLE32(p1 + 12, UInt32(dynOff))
        putLE32(p1 + 16, dynSize)
        putLE32(p1 + 20, dynSize)
        putLE32(p1 + 24, 6)
        putLE32(p1 + 28, 4)

        return elf
    }
}
