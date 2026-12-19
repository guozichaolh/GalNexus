import Foundation

public final class WebSavePersistenceStore: @unchecked Sendable {
    public let storageDirectory: URL
    private let localStorageFileURL: URL
    private let indexedDBFileURL: URL
    private let queue = DispatchQueue(label: "io.galnexus.web-save-store")

    private var localStorageItems: [String: String] = [:]
    private var indexedDBStores: [String: [String: [String: Any]]] = [:]

    public init(saveDirectory: URL) {
        self.storageDirectory = saveDirectory.appendingPathComponent("web_storage", isDirectory: true)
        self.localStorageFileURL = storageDirectory.appendingPathComponent("local_storage.json")
        self.indexedDBFileURL = storageDirectory.appendingPathComponent("indexeddb_mirror.json")
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        loadFromDisk()
    }

    public func snapshotLocalStorage() -> [String: String] {
        queue.sync { localStorageItems }
    }

    public func snapshotLocalStorageJSON() -> String {
        queue.sync {
            guard let data = try? JSONSerialization.data(withJSONObject: localStorageItems, options: []),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }
    }

    public func snapshotIndexedDBJSON() -> String {
        queue.sync {
            guard let data = try? JSONSerialization.data(withJSONObject: indexedDBStores, options: []),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }
    }

    public func setLocalStorageItem(key: String, value: String) {
        queue.sync {
            localStorageItems[key] = value
            persistLocalStorageLocked()
        }
    }

    public func removeLocalStorageItem(key: String) {
        queue.sync {
            localStorageItems.removeValue(forKey: key)
            persistLocalStorageLocked()
        }
    }

    public func clearLocalStorage() {
        queue.sync {
            localStorageItems.removeAll()
            persistLocalStorageLocked()
        }
    }

    public func replaceAllLocalStorage(_ items: [String: String]) {
        queue.sync {
            localStorageItems = items
            persistLocalStorageLocked()
        }
    }

    public func putIndexedDBItem(database: String, store: String, key: String, value: Any) {
        queue.sync {
            var dbMap = indexedDBStores[database] ?? [:]
            var storeMap = dbMap[store] ?? [:]
            storeMap[key] = value
            dbMap[store] = storeMap
            indexedDBStores[database] = dbMap
            persistIndexedDBLocked()
        }
    }

    public func deleteIndexedDBItem(database: String, store: String, key: String) {
        queue.sync {
            guard var dbMap = indexedDBStores[database],
                  var storeMap = dbMap[store] else { return }
            storeMap.removeValue(forKey: key)
            dbMap[store] = storeMap
            indexedDBStores[database] = dbMap
            persistIndexedDBLocked()
        }
    }

    public func clearIndexedDBStore(database: String, store: String) {
        queue.sync {
            var dbMap = indexedDBStores[database] ?? [:]
            dbMap[store] = [:]
            indexedDBStores[database] = dbMap
            persistIndexedDBLocked()
        }
    }

    public func applyStorageAPIPayload(_ jsonData: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let op = obj["op"] as? String else {
            return false
        }
        switch op {
        case "ls_replace_all":
            if let rawItems = obj["items"] as? [String: Any] {
                var clean: [String: String] = [:]
                for (k, v) in rawItems {
                    clean[k] = String(describing: v)
                }
                replaceAllLocalStorage(clean)
                return true
            }
        case "ls_set":
            if let k = obj["key"] as? String, let v = obj["value"] {
                setLocalStorageItem(key: k, value: String(describing: v))
                return true
            }
        case "ls_remove":
            if let k = obj["key"] as? String {
                removeLocalStorageItem(key: k)
                return true
            }
        case "ls_clear":
            clearLocalStorage()
            return true
        case "idb_put":
            if let db = obj["db"] as? String,
               let st = obj["store"] as? String,
               let key = obj["key"] as? String,
               let val = obj["value"] {
                putIndexedDBItem(database: db, store: st, key: key, value: val)
                return true
            }
        case "idb_delete":
            if let db = obj["db"] as? String,
               let st = obj["store"] as? String,
               let key = obj["key"] as? String {
                deleteIndexedDBItem(database: db, store: st, key: key)
                return true
            }
        case "idb_clear":
            if let db = obj["db"] as? String,
               let st = obj["store"] as? String {
                clearIndexedDBStore(database: db, store: st)
                return true
            }
        default:
            break
        }
        return false
    }

    public func wipeAll() {
        queue.sync {
            localStorageItems.removeAll()
            indexedDBStores.removeAll()
            try? FileManager.default.removeItem(at: localStorageFileURL)
            try? FileManager.default.removeItem(at: indexedDBFileURL)
        }
    }

    public func slotFileURL(for slot: Int) -> URL {
        storageDirectory.appendingPathComponent("slot_\(slot).json")
    }

    public func slotThumbnailURL(for slot: Int) -> URL {
        storageDirectory.appendingPathComponent("slot_\(slot).png")
    }

    public func slotBackupFileURL(for slot: Int) -> URL {
        storageDirectory.appendingPathComponent("slot_\(slot).json.bak")
    }

    public func canUndoSlotOverwrite(slot: Int) -> Bool {
        guard slot >= 0 && slot != EmulatorControlProfile.autoSaveSlotID else { return false }
        return FileManager.default.fileExists(atPath: slotBackupFileURL(for: slot).path)
    }

    @discardableResult
    public func undoSlotOverwrite(slot: Int) -> Bool {
        queue.sync {
            let bakURL = slotBackupFileURL(for: slot)
            let slotURL = slotFileURL(for: slot)
            let fm = FileManager.default
            guard fm.fileExists(atPath: bakURL.path) else { return false }
            do {
                if fm.fileExists(atPath: slotURL.path) {
                    try fm.removeItem(at: slotURL)
                }
                try fm.moveItem(at: bakURL, to: slotURL)
                return true
            } catch {
                return false
            }
        }
    }

    @discardableResult
    public func saveSlotSnapshot(slot: Int) -> Bool {
        queue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let payload: [String: Any] = [
                "localStorage": localStorageItems,
                "indexedDB": indexedDBStores
            ]
            guard JSONSerialization.isValidJSONObject(payload),
                  let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
                return false
            }
            let targetURL = slotFileURL(for: slot)
            if slot >= 0 && slot != EmulatorControlProfile.autoSaveSlotID && fm.fileExists(atPath: targetURL.path) {
                let bakURL = slotBackupFileURL(for: slot)
                try? fm.removeItem(at: bakURL)
                try? fm.copyItem(at: targetURL, to: bakURL)
            }
            do {
                try data.write(to: targetURL, options: .atomic)
                return true
            } catch {
                return false
            }
        }
    }

    @discardableResult
    public func loadSlotSnapshot(slot: Int) -> Bool {
        queue.sync {
            let url = slotFileURL(for: slot)
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return false
            }
            if let ls = obj["localStorage"] as? [String: String] {
                localStorageItems = ls
            } else if let lsAny = obj["localStorage"] as? [String: Any] {
                var clean: [String: String] = [:]
                for (k, v) in lsAny { clean[k] = String(describing: v) }
                localStorageItems = clean
            } else {
                localStorageItems = [:]
            }
            if let idb = obj["indexedDB"] as? [String: [String: [String: Any]]] {
                indexedDBStores = idb
            } else {
                indexedDBStores = [:]
            }
            persistLocalStorageLocked()
            persistIndexedDBLocked()
            return true
        }
    }

    public func deleteSlotSnapshot(slot: Int) {
        queue.sync {
            try? FileManager.default.removeItem(at: slotFileURL(for: slot))
            try? FileManager.default.removeItem(at: slotThumbnailURL(for: slot))
        }
    }

    public func slotMetadata(slot: Int) -> (exists: Bool, updatedAt: Date?, sizeBytes: Int64) {
        let url = slotFileURL(for: slot)
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return (false, nil, 0)
        }
        let date = attrs[.modificationDate] as? Date
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return (true, date, size)
    }

    private func loadFromDisk() {
        if let lsData = try? Data(contentsOf: localStorageFileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: lsData) {
            localStorageItems = decoded
        }
        if let idbData = try? Data(contentsOf: indexedDBFileURL),
           let decoded = try? JSONSerialization.jsonObject(with: idbData) as? [String: [String: [String: Any]]] {
            indexedDBStores = decoded
        }
    }

    private func persistLocalStorageLocked() {
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: localStorageItems, options: [.sortedKeys]) else {
            return
        }
        try? data.write(to: localStorageFileURL, options: .atomic)
    }

    private func persistIndexedDBLocked() {
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        guard JSONSerialization.isValidJSONObject(indexedDBStores),
              let data = try? JSONSerialization.data(withJSONObject: indexedDBStores, options: []) else {
            return
        }
        try? data.write(to: indexedDBFileURL, options: .atomic)
    }
}
