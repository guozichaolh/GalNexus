import GalCoreABI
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

private let testCoreID = "galnexus.unit_test.core".withCString { strdup($0)! }
private let testCoreName = "UnitTestCore".withCString { strdup($0)! }
private let testCoreVer = "1.0.0".withCString { strdup($0)! }
private let testCoreLic = "MIT".withCString { strdup($0)! }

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

    func testCleanMappedFileAndExclusiveArena() throws {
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
        vtable.init = testCoreInit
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
}
