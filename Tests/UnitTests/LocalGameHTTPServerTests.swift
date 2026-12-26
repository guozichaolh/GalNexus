import XCTest
@testable import GalNexus

final class LocalGameHTTPServerTests: XCTestCase {
    private var tempRoot: URL!
    private var gameDir: URL!
    private var saveDir: URL!
    private var server: LocalGameHTTPServer!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("GalHTTPTests-\(UUID().uuidString)", isDirectory: true)
        gameDir = tempRoot.appendingPathComponent("Game", isDirectory: true)
        saveDir = tempRoot.appendingPathComponent("Save", isDirectory: true)
        try FileManager.default.createDirectory(at: gameDir.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)

        try Data("<html><body>Hello GalNexus</body></html>".utf8).write(to: gameDir.appendingPathComponent("index.html"))
        try Data("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8).write(to: gameDir.appendingPathComponent("Assets/SampleClip.bin"))

        let store = WebSavePersistenceStore(saveDirectory: saveDir)
        server = LocalGameHTTPServer(rootURL: gameDir, isSecurityScoped: false, saveStore: store)
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testServesFilesRangeCaseInsensitiveAndRejectsTraversal() async throws {
        let baseURL = try await server.start()
        XCTAssertEqual(baseURL.host, "127.0.0.1")

        // 1. Standard GET 200
        let (indexData, indexResp) = try await URLSession.shared.data(from: baseURL.appendingPathComponent("index.html"))
        XCTAssertEqual((indexResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: indexData, encoding: .utf8)?.contains("Hello GalNexus") == true)

        // 2. HTTP Range 206 Partial Content + Case-insensitive path fallback
        var rangeReq = URLRequest(url: baseURL.appendingPathComponent("assets/sampleclip.bin"))
        rangeReq.setValue("bytes=4-11", forHTTPHeaderField: "Range")
        let (sliceData, sliceResp) = try await URLSession.shared.data(for: rangeReq)
        let httpSlice = try XCTUnwrap(sliceResp as? HTTPURLResponse)
        XCTAssertEqual(httpSlice.statusCode, 206)
        XCTAssertEqual(String(data: sliceData, encoding: .utf8), "456789AB")

        // 3. Traversal rejection
        let traversalURL = URL(string: "\(baseURL.absoluteString)../Save/secret.txt")!
        let (_, travResp) = try await URLSession.shared.data(from: traversalURL)
        let travCode = (travResp as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertTrue(travCode == 403 || travCode == 404)

        // 4. Storage API POST + GET round-trip
        var postReq = URLRequest(url: baseURL.appendingPathComponent("__galnexus__/api/storage"))
        postReq.httpMethod = "POST"
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.httpBody = Data("{\"op\":\"ls_set\",\"key\":\"slot1\",\"value\":\"chapter3\"}".utf8)
        let (_, postResp) = try await URLSession.shared.data(for: postReq)
        XCTAssertEqual((postResp as? HTTPURLResponse)?.statusCode, 200)

        let (getStorageData, _) = try await URLSession.shared.data(from: baseURL.appendingPathComponent("__galnexus__/api/storage"))
        let storageText = String(data: getStorageData, encoding: .utf8) ?? ""
        XCTAssertTrue(storageText.contains("chapter3"))
    }

    func testETag304NotModifiedAndMediaCacheHeaders() async throws {
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: gameDir.appendingPathComponent("Assets/cover.png"))
        let baseURL = try await server.start()

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg)

        let (_, htmlResp) = try await session.data(from: baseURL.appendingPathComponent("index.html"))
        let httpHTML = try XCTUnwrap(htmlResp as? HTTPURLResponse)
        XCTAssertEqual(httpHTML.statusCode, 200)
        XCTAssertEqual(httpHTML.value(forHTTPHeaderField: "Cache-Control"), "no-cache")

        let (_, pngResp) = try await session.data(from: baseURL.appendingPathComponent("Assets/cover.png"))
        let httpPNG = try XCTUnwrap(pngResp as? HTTPURLResponse)
        XCTAssertEqual(httpPNG.statusCode, 200)
        XCTAssertEqual(httpPNG.value(forHTTPHeaderField: "Cache-Control"), "private, max-age=3600")
        let etag = try XCTUnwrap(httpPNG.value(forHTTPHeaderField: "ETag"))
        XCTAssertFalse(etag.isEmpty)

        var condReq = URLRequest(url: baseURL.appendingPathComponent("Assets/cover.png"))
        condReq.cachePolicy = .reloadIgnoringLocalCacheData
        condReq.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (notModData, notModResp) = try await session.data(for: condReq)
        let http304 = try XCTUnwrap(notModResp as? HTTPURLResponse)
        XCTAssertEqual(http304.statusCode, 304)
        XCTAssertTrue(notModData.isEmpty)
    }

    func testSandboxedNWFSExtendedRenameAppendCopyAndRmdir() async throws {
        let baseURL = try await server.start()

        func postFS(_ payload: [String: Any]) async throws -> (Int, [String: Any]) {
            var req = URLRequest(url: baseURL.appendingPathComponent("__galnexus__/api/fs"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return (code, json)
        }

        let (c1, r1) = try await postFS(["op": "writeFile", "path": "save/log.txt", "data": "hello ", "encoding": "utf8"])
        XCTAssertEqual(c1, 200); XCTAssertEqual(r1["ok"] as? Bool, true)

        let (c2, r2) = try await postFS(["op": "appendFile", "path": "save/log.txt", "data": "world", "encoding": "utf8"])
        XCTAssertEqual(c2, 200); XCTAssertEqual(r2["ok"] as? Bool, true)

        let (c3, r3) = try await postFS(["op": "copyFile", "path": "save/log.txt", "destPath": "save/copy.txt"])
        XCTAssertEqual(c3, 200); XCTAssertEqual(r3["ok"] as? Bool, true)

        let (c4, r4) = try await postFS(["op": "rename", "path": "save/copy.txt", "destPath": "save/moved.txt"])
        XCTAssertEqual(c4, 200); XCTAssertEqual(r4["ok"] as? Bool, true)

        let (_, readRes) = try await postFS(["op": "readFile", "path": "save/moved.txt", "encoding": "utf8"])
        XCTAssertEqual(readRes["data"] as? String, "hello world")

        let (cBad, _) = try await postFS(["op": "rename", "path": "save/moved.txt", "destPath": "../escape.txt"])
        XCTAssertEqual(cBad, 403)

        let (cDel, _) = try await postFS(["op": "rmdir", "path": "save"])
        XCTAssertEqual(cDel, 200)
        let (_, existsRes) = try await postFS(["op": "exists", "path": "save/moved.txt"])
        XCTAssertEqual(existsRes["exists"] as? Bool, false)
    }
}
