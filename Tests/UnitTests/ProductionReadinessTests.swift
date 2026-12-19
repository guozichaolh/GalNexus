import Foundation
import GalCoreABI
import XCTest
@testable import GalNexus

private struct ProdTestCoreState {
    var jitAvailable: Bool = false
    var jitEnabled: Bool = false
    var jitLimitMB: UInt32 = 0
}

private var prodLastJITAvailable = false
private var prodLastJITEnabled = false
private var prodLastJITLimitMB: UInt32 = 0
private var prodJITNotifyCount = 0

private func prodCoreInit(
    _ config: UnsafePointer<gal_core_init_config_t>?,
    _ outCtx: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> gal_result_t {
    guard config != nil, let outCtx else { return GAL_ERR_INVALID_ARG }
    let ptr = UnsafeMutablePointer<ProdTestCoreState>.allocate(capacity: 1)
    ptr.initialize(to: ProdTestCoreState())
    outCtx.pointee = UnsafeMutableRawPointer(ptr)
    return GAL_OK
}

private func prodCoreLoadGame(
    _ ctx: UnsafeMutableRawPointer?,
    _ params: UnsafePointer<gal_game_launch_params_t>?
) -> gal_result_t {
    guard ctx != nil, params != nil else { return GAL_ERR_INVALID_ARG }
    return GAL_OK
}

private func prodCoreFrameStep(_ ctx: UnsafeMutableRawPointer?, _ delta: Double) -> gal_result_t {
    (ctx != nil && delta >= 0) ? GAL_OK : GAL_ERR_INVALID_ARG
}

private func prodCoreNotifyJIT(
    _ ctx: UnsafeMutableRawPointer?,
    _ jitAvailable: Bool,
    _ jitEnabled: Bool,
    _ cacheLimitMB: UInt32
) {
    guard let ctx else { return }
    let state = ctx.assumingMemoryBound(to: ProdTestCoreState.self)
    state.pointee.jitAvailable = jitAvailable
    state.pointee.jitEnabled = jitEnabled
    state.pointee.jitLimitMB = cacheLimitMB
    prodLastJITAvailable = jitAvailable
    prodLastJITEnabled = jitEnabled
    prodLastJITLimitMB = cacheLimitMB
    prodJITNotifyCount += 1
}

private func prodCoreTeardown(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let state = ctx.assumingMemoryBound(to: ProdTestCoreState.self)
    state.deinitialize(count: 1)
    state.deallocate()
}

private let prodTestCoreID = UnsafePointer(strdup("galnexus.prod_test.jit_notify")!)
private let prodTestCoreName = UnsafePointer(strdup("ProdJITNotifyTestCore")!)
private let prodTestCoreVer = UnsafePointer(strdup("1.0.0")!)
private let prodTestCoreLic = UnsafePointer(strdup("MIT")!)
private let persistentProdTestVTablePtr: UnsafeMutablePointer<gal_core_vtable_t> = {
    let ptr = UnsafeMutablePointer<gal_core_vtable_t>.allocate(capacity: 1)
    ptr.initialize(to: gal_core_vtable_t())
    return ptr
}()

final class ProductionReadinessTests: XCTestCase {
    func testBundledInfoPlistHasRequiredProductionKeys() {
        let appBundle = Bundle(for: GalCoreBridge.self)
        guard let info = appBundle.infoDictionary else {
            XCTFail("Host app Info.plist missing")
            return
        }
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "io.galnexus.app")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "1.2.0")
        XCTAssertEqual(info["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(info["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertNotNil(info["UILaunchScreen"] as? [String: Any])
        let localNetDesc = info["NSLocalNetworkUsageDescription"] as? String ?? ""
        XCTAssertFalse(localNetDesc.isEmpty)
        let ats = info["NSAppTransportSecurity"] as? [String: Any]
        XCTAssertEqual(ats?["NSAllowsLocalNetworking"] as? Bool, true)
        let docTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        XCTAssertFalse(docTypes.isEmpty)
        let utTypes = info["UTImportedTypeDeclarations"] as? [[String: Any]] ?? []
        XCTAssertFalse(utTypes.isEmpty)
    }

    @MainActor
    func testBundledCJKFallbackFontAndEncodingSeeding() throws {
        guard let fontURL = EncodingService.bundledFallbackFontURL() else {
            XCTFail("GalNexusFallbackCJK.ttf must be bundled inside the app")
            return
        }
        let data = try Data(contentsOf: fontURL, options: .mappedIfSafe)
        XCTAssertGreaterThan(data.count, 1_000_000)
        XCTAssertEqual(data.prefix(4), Data([0x00, 0x01, 0x00, 0x00]))

        let tempBase = FileManager.default.temporaryDirectory.appendingPathComponent("gal-font-seed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let service = EncodingService(baseDirectory: tempBase)
        XCTAssertTrue(service.hasBundledFallbackFont)
        let seededURL = service.fontsDirectory.appendingPathComponent(EncodingService.defaultCoreFontFileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: seededURL.path))
        XCTAssertEqual(service.resolvedFallbackFontPath(), seededURL.path)
        XCTAssertFalse(service.installedFonts.contains(where: { $0.fileName == EncodingService.defaultCoreFontFileName }))
    }

    func testWiFiTransferServerStreamingUploadWebDAVAndFolderImport() async throws {
        let tempBase = FileManager.default.temporaryDirectory.appendingPathComponent("gal-wifi-test-\(UUID().uuidString)", isDirectory: true)
        let libBase = FileManager.default.temporaryDirectory.appendingPathComponent("gal-lib-wifi-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempBase)
            try? FileManager.default.removeItem(at: libBase)
        }

        let server = await MainActor.run { WiFiTransferServer(baseDirectory: tempBase) }
        let library = await MainActor.run { GameLibraryStore(baseDirectory: libBase) }
        await MainActor.run { server.start(preferredPort: 0, loopbackOnly: true) }
        defer {
            Task { @MainActor in server.stop() }
        }

        var port: UInt16 = 0
        for _ in 0..<200 {
            port = await MainActor.run { server.activePort }
            if port > 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(port, 0, "WiFiTransferServer failed to bind ephemeral port")

        let baseURL = URL(string: "http://127.0.0.1:\(port)")!
        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.timeoutIntervalForRequest = 10
        urlConfig.timeoutIntervalForResource = 15
        let session = URLSession(configuration: urlConfig)

        // 1. Streaming raw POST /upload (300 KiB multi-chunk payload)
        var uploadPayload = Data(count: 300 * 1024)
        uploadPayload.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<(300 * 1024) {
                ptr[i] = UInt8((i * 37 + 13) & 0xFF)
            }
        }
        var postReq = URLRequest(url: baseURL.appendingPathComponent("upload").appending(queryItems: [URLQueryItem(name: "filename", value: "stream_test.bin")]))
        postReq.httpMethod = "POST"
        postReq.httpBody = uploadPayload
        let (_, postResp) = try await session.data(for: postReq)
        XCTAssertEqual((postResp as? HTTPURLResponse)?.statusCode, 200)

        let uploadedFileURL = await MainActor.run { server.inboxDirectory.appendingPathComponent("stream_test.bin") }
        let diskBytes = try Data(contentsOf: uploadedFileURL)
        XCTAssertEqual(diskBytes, uploadPayload)

        // 2. WebDAV MKCOL + PUT + PROPFIND + streaming GET
        var mkcolReq = URLRequest(url: baseURL.appendingPathComponent("webdav/WebDemoGame"))
        mkcolReq.httpMethod = "MKCOL"
        let (_, mkcolResp) = try await session.data(for: mkcolReq)
        XCTAssertEqual((mkcolResp as? HTTPURLResponse)?.statusCode, 201)

        let htmlData = Data("<!doctype html><html><body>GalNexus WebDAV OK</body></html>".utf8)
        var putReq = URLRequest(url: baseURL.appendingPathComponent("webdav/WebDemoGame/index.html"))
        putReq.httpMethod = "PUT"
        putReq.httpBody = htmlData
        let (_, putResp) = try await session.data(for: putReq)
        XCTAssertEqual((putResp as? HTTPURLResponse)?.statusCode, 201)

        var propReq = URLRequest(url: baseURL.appendingPathComponent("webdav/"))
        propReq.httpMethod = "PROPFIND"
        let (propData, propResp) = try await session.data(for: propReq)
        XCTAssertEqual((propResp as? HTTPURLResponse)?.statusCode, 207)
        let propXML = String(data: propData, encoding: .utf8) ?? ""
        XCTAssertTrue(propXML.contains("WebDemoGame"))

        let (getData, getResp) = try await session.data(from: baseURL.appendingPathComponent("webdav/WebDemoGame/index.html"))
        XCTAssertEqual((getResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(getData, htmlData)

        await MainActor.run { server.refreshInboxListing() }
        let items = await MainActor.run { server.receivedFiles }
        XCTAssertTrue(items.contains(where: { $0.fileName == "stream_test.bin" && !$0.isDirectory }))
        guard let dirItem = items.first(where: { $0.fileName == "WebDemoGame" && $0.isDirectory }) else {
            XCTFail("Expected WebDAV folder WebDemoGame in receivedFiles")
            return
        }

        // 3. Direct Inbox folder import into GameLibraryStore
        let imported = try await MainActor.run {
            try library.importSandboxFolder(from: dirItem.fileURL, moveSource: true)
        }
        XCTAssertEqual(imported.title, "WebDemoGame")
        XCTAssertEqual(imported.storageMode, .localSandbox)
        await MainActor.run { server.refreshInboxListing() }
        let remaining = await MainActor.run { server.receivedFiles }
        XCTAssertFalse(remaining.contains(where: { $0.fileName == "WebDemoGame" }))
    }

    @MainActor
    func testGalCoreBridgeActiveCoreAttachAndJITNotification() {
        prodJITNotifyCount = 0
        persistentProdTestVTablePtr.pointee = gal_core_vtable_t()
        persistentProdTestVTablePtr.pointee.abi_version = GAL_CORE_ABI_VERSION
        persistentProdTestVTablePtr.pointee.descriptor = gal_core_descriptor_t(
            core_id: prodTestCoreID,
            display_name: prodTestCoreName,
            version: prodTestCoreVer,
            license_spdx: prodTestCoreLic,
            engine_id: GAL_ENGINE_VNDS,
            supported_jit_backend: GAL_JIT_BACKEND_NONE,
            supports_savestates: false,
            supports_text_hook: false
        )
        persistentProdTestVTablePtr.pointee.`init` = prodCoreInit
        persistentProdTestVTablePtr.pointee.load_game = prodCoreLoadGame
        persistentProdTestVTablePtr.pointee.frame_step = prodCoreFrameStep
        persistentProdTestVTablePtr.pointee.notify_jit_state_changed = prodCoreNotifyJIT
        persistentProdTestVTablePtr.pointee.teardown = prodCoreTeardown
        XCTAssertEqual(gal_core_register_vtable(UnsafePointer(persistentProdTestVTablePtr)), GAL_OK)

        var cfg = gal_core_init_config_t()
        cfg.abi_version = GAL_CORE_ABI_VERSION
        var handle: OpaquePointer?
        XCTAssertEqual(gal_core_init(prodTestCoreID, &cfg, &handle), GAL_OK)
        XCTAssertNotNil(handle)

        let bridge = GalCoreBridge(autoInitialize: false)
        XCTAssertTrue(bridge.registeredCores.contains(where: { $0.coreID == "galnexus.prod_test.jit_notify" }))
        bridge.attachActiveCore(handle, jitOverride: .preferJIT)
        XCTAssertTrue(bridge.isNativeCoreActive)
        XCTAssertEqual(bridge.currentActiveJITOverride, .preferJIT)

        bridge.notifyActiveCoreJITChanged(available: true, enabled: true, cacheLimitMB: 48)
        XCTAssertEqual(prodJITNotifyCount, 1)
        XCTAssertTrue(prodLastJITAvailable)
        XCTAssertTrue(prodLastJITEnabled)
        XCTAssertEqual(prodLastJITLimitMB, 48)

        bridge.detachActiveCore(handle)
        XCTAssertFalse(bridge.isNativeCoreActive)
        XCTAssertEqual(bridge.currentActiveJITOverride, .inherit)

        bridge.notifyActiveCoreJITChanged(available: false, enabled: false, cacheLimitMB: 32)
        XCTAssertEqual(prodJITNotifyCount, 1)

        gal_core_teardown(&handle)
        XCTAssertNil(handle)
    }
}
