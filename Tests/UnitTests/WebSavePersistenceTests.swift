import XCTest
@testable import GalNexus

final class WebSavePersistenceTests: XCTestCase {
    private var tempSaveDir: URL!

    override func setUpWithError() throws {
        tempSaveDir = FileManager.default.temporaryDirectory.appendingPathComponent("GalSaveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempSaveDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempSaveDir)
    }

    func testPersistsLocalStorageAndIndexedDBAcrossRestarts() throws {
        let store1 = WebSavePersistenceStore(saveDirectory: tempSaveDir)
        store1.setLocalStorageItem(key: "tyrano_auto", value: "{\"label\":\"scene2\"}")
        store1.putIndexedDBItem(database: "rmmzsave", store: "savefiles", key: "file1", value: ["gold": 500, "mapId": 4])

        // Re-instantiate store from same directory (simulates app relaunch / port change)
        let store2 = WebSavePersistenceStore(saveDirectory: tempSaveDir)
        let ls = store2.snapshotLocalStorage()
        XCTAssertEqual(ls["tyrano_auto"], "{\"label\":\"scene2\"}")

        let idbJSON = store2.snapshotIndexedDBJSON()
        XCTAssertTrue(idbJSON.contains("rmmzsave"))
        XCTAssertTrue(idbJSON.contains("500"))

        store2.removeLocalStorageItem(key: "tyrano_auto")
        let store3 = WebSavePersistenceStore(saveDirectory: tempSaveDir)
        XCTAssertNil(store3.snapshotLocalStorage()["tyrano_auto"])
    }
}
