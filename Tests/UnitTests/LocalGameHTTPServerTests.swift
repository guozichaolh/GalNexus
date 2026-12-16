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
}
