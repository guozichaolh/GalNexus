import Foundation
import Network

public final class LocalGameHTTPServer {
    public let rootURL: URL
    public let fontsDirectory: URL?
    public let saveStore: WebSavePersistenceStore

    private let isSecurityScoped: Bool
    private var securityAccessActive = false
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "io.galnexus.local-http", qos: .userInitiated)
    private var caseIndexCache: [String: URL] = [:]
    private let indexLock = NSLock()

    public private(set) var port: UInt16 = 0

    public init(
        rootURL: URL,
        isSecurityScoped: Bool = false,
        fontsDirectory: URL? = nil,
        saveStore: WebSavePersistenceStore
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.isSecurityScoped = isSecurityScoped
        self.fontsDirectory = fontsDirectory?.standardizedFileURL
        self.saveStore = saveStore
    }

    deinit {
        stop()
    }

    public func start() async throws -> URL {
        if let existingListener = listener, existingListener.state == .ready, port > 0 {
            return URL(string: "http://127.0.0.1:\(port)/")!
        }

        if isSecurityScoped && !securityAccessActive {
            securityAccessActive = rootURL.startAccessingSecurityScopedResource()
        }

        return try await withCheckedThrowingContinuation { continuation in
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

                final class ResumeOnceFlag: @unchecked Sendable {
                    private let lock = NSLock()
                    private var claimed = false

                    func tryClaim() -> Bool {
                        lock.lock()
                        defer { lock.unlock() }
                        if claimed { return false }
                        claimed = true
                        return true
                    }
                }

                let newListener = try NWListener(using: params)
                self.listener = newListener
                let resumeFlag = ResumeOnceFlag()

                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if resumeFlag.tryClaim() {
                            let boundPort = newListener.port?.rawValue ?? 0
                            self.port = boundPort
                            continuation.resume(returning: URL(string: "http://127.0.0.1:\(boundPort)/")!)
                        }
                    case .failed(let err):
                        if resumeFlag.tryClaim() {
                            continuation.resume(throwing: err)
                        }
                    case .cancelled:
                        if resumeFlag.tryClaim() {
                            continuation.resume(throwing: CancellationError())
                        }
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] conn in
                    self?.acceptConnection(conn)
                }
                newListener.start(queue: queue)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        port = 0
        if securityAccessActive {
            rootURL.stopAccessingSecurityScopedResource()
            securityAccessActive = false
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()

        func readLoop() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else {
                    connection.cancel()
                    return
                }
                if let data, !data.isEmpty {
                    buffer.append(data)
                    if let parsed = Self.parseRequestIfComplete(buffer: buffer, forceComplete: false) {
                        self.handleParsedRequest(parsed, on: connection)
                        return
                    }
                }
                if isComplete || error != nil {
                    if let parsed = Self.parseRequestIfComplete(buffer: buffer, forceComplete: true) {
                        self.handleParsedRequest(parsed, on: connection)
                    } else {
                        connection.cancel()
                    }
                    return
                }
                readLoop()
            }
        }
        readLoop()
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private static func parseRequestIfComplete(buffer: Data, forceComplete: Bool) -> HTTPRequest? {
        let sep = Data("\r\n\r\n".utf8)
        guard let hdrEnd = buffer.range(of: sep) else { return nil }
        let hdrData = buffer.subdata(in: 0..<hdrEnd.lowerBound)
        guard let hdrText = String(data: hdrData, encoding: .utf8) else { return nil }
        let lines = hdrText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let tokens = requestLine.split(separator: " ")
        guard tokens.count >= 2 else { return nil }

        let method = String(tokens[0]).uppercased()
        let rawTarget = String(tokens[1])
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = hdrEnd.upperBound
        let available = buffer.count - bodyStart
        if available < contentLength && !forceComplete {
            return nil
        }
        let bodyEnd = min(buffer.count, bodyStart + max(0, contentLength))
        let body = bodyEnd > bodyStart ? buffer.subdata(in: bodyStart..<bodyEnd) : Data()
        return HTTPRequest(method: method, path: pathOnly, headers: headers, body: body)
    }

    private func handleParsedRequest(_ req: HTTPRequest, on conn: NWConnection) {
        if req.method == "OPTIONS" {
            sendSimpleResponse(
                conn,
                status: "204 No Content",
                contentType: "text/plain",
                extraHeaders: [
                    "Access-Control-Allow-Origin": "*",
                    "Access-Control-Allow-Methods": "GET, HEAD, POST, DELETE, OPTIONS",
                    "Access-Control-Allow-Headers": "Content-Type, Range"
                ],
                body: Data()
            )
            return
        }

        // Storage persistence API
        if req.path == "/__galnexus__/api/storage" {
            switch req.method {
            case "GET":
                let payload = "{\"localStorage\":\(saveStore.snapshotLocalStorageJSON()),\"indexedDB\":\(saveStore.snapshotIndexedDBJSON())}"
                sendSimpleResponse(conn, status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(payload.utf8))
            case "POST":
                let ok = saveStore.applyStorageAPIPayload(req.body)
                sendSimpleResponse(
                    conn,
                    status: ok ? "200 OK" : "400 Bad Request",
                    contentType: "application/json",
                    body: Data((ok ? "{\"ok\":true}" : "{\"ok\":false}").utf8)
                )
            case "DELETE":
                saveStore.wipeAll()
                sendSimpleResponse(conn, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            default:
                sendSimpleResponse(conn, status: "405 Method Not Allowed", contentType: "text/plain", body: Data())
            }
            return
        }

        // Sandboxed NW.js / Node.js fs compatibility endpoint (Tyranor-grade PC RPG Maker MV/MZ plugin support)
        if req.path == "/__galnexus__/api/fs" {
            guard req.method == "POST" else {
                sendSimpleResponse(conn, status: "405 Method Not Allowed", contentType: "text/plain", body: Data())
                return
            }
            let (status, jsonData) = handleSandboxedFSRequest(req.body)
            sendSimpleResponse(conn, status: status, contentType: "application/json; charset=utf-8", body: jsonData)
            return
        }

        // Custom user font serving under /__galnexus__/fonts/<name>
        if req.path.hasPrefix("/__galnexus__/fonts/") {
            let fontName = String(req.path.dropFirst("/__galnexus__/fonts/".count)).removingPercentEncoding ?? ""
            guard let fontsDir = fontsDirectory,
                  let resolvedFont = resolveSafeFile(relativePath: fontName, under: fontsDir, allowCaseInsensitive: true) else {
                sendSimpleResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("Font Not Found".utf8))
                return
            }
            serveFile(resolvedFont, req: req, on: conn)
            return
        }

        guard req.method == "GET" || req.method == "HEAD" else {
            sendSimpleResponse(conn, status: "405 Method Not Allowed", contentType: "text/plain", body: Data())
            return
        }

        let decodedPath = req.path.removingPercentEncoding ?? req.path
        if Self.containsPathTraversal(decodedPath) {
            sendSimpleResponse(conn, status: "403 Forbidden", contentType: "text/plain", body: Data("Forbidden".utf8))
            return
        }

        var rel = decodedPath
        if rel.hasPrefix("/") { rel.removeFirst() }
        if rel.isEmpty { rel = "index.html" }

        // Handle single-file rootURL (e.g., standalone Twine HTML)
        var rootIsDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &rootIsDir)
        if !rootIsDir.boolValue {
            if rel == "index.html" || rel == rootURL.lastPathComponent {
                serveFile(rootURL, req: req, on: conn)
            } else {
                sendSimpleResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
            }
            return
        }

        guard let fileURL = resolveSafeFile(relativePath: rel, under: rootURL, allowCaseInsensitive: true) else {
            sendSimpleResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
            return
        }
        serveFile(fileURL, req: req, on: conn)
    }

    private static func containsPathTraversal(_ rawPath: String) -> Bool {
        let norm = rawPath.replacingOccurrences(of: "\\", with: "/")
        return norm.split(separator: "/").contains("..")
    }

    private func resolveSafeFile(relativePath: String, under baseDir: URL, allowCaseInsensitive: Bool) -> URL? {
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/").map(String.init)
        guard !components.contains("..") else { return nil }

        let candidate = components.reduce(baseDir) { $0.appendingPathComponent($1) }.standardizedFileURL
        let basePath = baseDir.path
        guard candidate.path == basePath || candidate.path.hasPrefix(basePath + "/") else {
            return nil
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate.path, isDirectory: &isDir) {
            if isDir.boolValue {
                let indexCandidate = candidate.appendingPathComponent("index.html")
                if fm.fileExists(atPath: indexCandidate.path) {
                    return indexCandidate
                }
                return nil
            }
            return candidate
        }

        if allowCaseInsensitive && baseDir == rootURL {
            let key = components.joined(separator: "/").lowercased()
            if let hit = lookupCaseInsensitive(lowerRelativePath: key) {
                return hit
            }
        }
        return nil
    }

    private func lookupCaseInsensitive(lowerRelativePath: String) -> URL? {
        indexLock.lock()
        if let existing = caseIndexCache[lowerRelativePath] {
            indexLock.unlock()
            return existing
        }
        let shouldPopulate = caseIndexCache.isEmpty
        indexLock.unlock()

        if shouldPopulate {
            var built: [String: URL] = [:]
            if let enumerator = FileManager.default.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                let rootPath = rootURL.path
                for case let url as URL in enumerator {
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir { continue }
                    let full = url.standardizedFileURL.path
                    if full.hasPrefix(rootPath + "/") {
                        let rel = String(full.dropFirst(rootPath.count + 1)).lowercased()
                        built[rel] = url
                    }
                }
            }
            indexLock.lock()
            caseIndexCache = built
            let hit = caseIndexCache[lowerRelativePath]
            indexLock.unlock()
            return hit
        }
        return nil
    }

    private func serveFile(_ fileURL: URL, req: HTTPRequest, on conn: NWConnection) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let totalSize = (attrs[.size] as? NSNumber)?.int64Value else {
            sendSimpleResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
            return
        }

        let mime = Self.mimeType(for: fileURL.pathExtension)
        let modDate = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let mtimeMs = Int64((modDate * 1000.0).rounded())
        let etag = "\"\(totalSize)-\(mtimeMs)\""
        let isCacheableMedia = Self.isStaticCacheableExtension(fileURL.pathExtension)
        var status = "200 OK"
        var startOffset: Int64 = 0
        var endOffset: Int64 = max(0, totalSize - 1)
        var extraHeaders: [String: String] = [
            "Accept-Ranges": "bytes",
            "Access-Control-Allow-Origin": "*",
            "ETag": etag,
            "Cache-Control": isCacheableMedia ? "private, max-age=3600" : "no-cache"
        ]

        if req.headers["range"] == nil,
           let ifNoneMatch = req.headers["if-none-match"],
           Self.ifNoneMatchMatches(header: ifNoneMatch, etag: etag) {
            var header = "HTTP/1.1 304 Not Modified\r\nConnection: close\r\n"
            for (k, v) in extraHeaders {
                header += "\(k): \(v)\r\n"
            }
            header += "\r\n"
            conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                conn.cancel()
            })
            return
        }

        if let rangeHeader = req.headers["range"], totalSize > 0,
           let parsedRange = Self.parseByteRange(rangeHeader, totalSize: totalSize) {
            startOffset = parsedRange.lowerBound
            endOffset = parsedRange.upperBound
            status = "206 Partial Content"
            extraHeaders["Content-Range"] = "bytes \(startOffset)-\(endOffset)/\(totalSize)"
        } else if req.headers["range"] != nil && totalSize > 0 {
            sendSimpleResponse(
                conn,
                status: "416 Range Not Satisfiable",
                contentType: "text/plain",
                extraHeaders: ["Content-Range": "bytes */\(totalSize)"],
                body: Data()
            )
            return
        }

        let contentLength: Int64 = totalSize == 0 ? 0 : (endOffset - startOffset + 1)
        var headerText = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(contentLength)\r\nConnection: close\r\n"
        for (k, v) in extraHeaders {
            headerText += "\(k): \(v)\r\n"
        }
        headerText += "\r\n"

        guard req.method != "HEAD", contentLength > 0 else {
            conn.send(content: Data(headerText.utf8), completion: .contentProcessed { _ in
                conn.cancel()
            })
            return
        }

        guard let fh = try? FileHandle(forReadingFrom: fileURL) else {
            sendSimpleResponse(conn, status: "500 Internal Server Error", contentType: "text/plain", body: Data())
            return
        }

        do {
            try fh.seek(toOffset: UInt64(startOffset))
        } catch {
            try? fh.close()
            sendSimpleResponse(conn, status: "500 Internal Server Error", contentType: "text/plain", body: Data())
            return
        }

        let chunkSize = 262144
        var remaining = contentLength

        func streamNextChunk() {
            guard remaining > 0 else {
                try? fh.close()
                conn.cancel()
                return
            }
            let toRead = Int(min(Int64(chunkSize), remaining))
            let chunk = (try? fh.read(upToCount: toRead)) ?? Data()
            if chunk.isEmpty {
                try? fh.close()
                conn.cancel()
                return
            }
            remaining -= Int64(chunk.count)
            conn.send(content: chunk, completion: .contentProcessed { error in
                if error != nil || remaining <= 0 {
                    try? fh.close()
                    conn.cancel()
                } else {
                    streamNextChunk()
                }
            })
        }

        conn.send(content: Data(headerText.utf8), completion: .contentProcessed { error in
            if error != nil {
                try? fh.close()
                conn.cancel()
            } else {
                streamNextChunk()
            }
        })
    }

    private static func ifNoneMatchMatches(header: String, etag: String) -> Bool {
        let target = etag.trimmingCharacters(in: .whitespaces)
        for token in header.split(separator: ",") {
            var candidate = token.trimmingCharacters(in: .whitespaces)
            if candidate == "*" {
                return true
            }
            if candidate.hasPrefix("W/") {
                candidate = String(candidate.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if candidate == target {
                return true
            }
        }
        return false
    }

    private static func parseByteRange(_ header: String, totalSize: Int64) -> ClosedRange<Int64>? {
        let lower = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard lower.hasPrefix("bytes=") else { return nil }
        let spec = String(lower.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }

        if parts[0].isEmpty, let suffix = Int64(parts[1]), suffix > 0 {
            let start = max(0, totalSize - suffix)
            return start...(totalSize - 1)
        }
        guard let start = Int64(parts[0]), start >= 0, start < totalSize else {
            return nil
        }
        if parts[1].isEmpty {
            return start...(totalSize - 1)
        }
        guard let requestedEnd = Int64(parts[1]), requestedEnd >= start else {
            return nil
        }
        return start...min(requestedEnd, totalSize - 1)
    }

    private func handleSandboxedFSRequest(_ body: Data) -> (String, Data) {
        func jsonData(_ dict: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: dict, options: [])) ?? Data("{\"ok\":false}".utf8)
        }

        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let op = obj["op"] as? String else {
            return ("400 Bad Request", jsonData(["ok": false, "error": "invalid_json"]))
        }

        let relRaw = (obj["path"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
        if Self.containsPathTraversal(relRaw) {
            return ("403 Forbidden", jsonData(["ok": false, "error": "path_traversal_denied"]))
        }

        let components = relRaw.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        let cleanRel = components.joined(separator: "/")

        let nwfsRoot = saveStore.storageDirectory.appendingPathComponent("nwfs", isDirectory: true).standardizedFileURL
        try? FileManager.default.createDirectory(at: nwfsRoot, withIntermediateDirectories: true)

        let overlayURL = components.reduce(nwfsRoot) { $0.appendingPathComponent($1) }.standardizedFileURL
        guard overlayURL.path == nwfsRoot.path || overlayURL.path.hasPrefix(nwfsRoot.path + "/") else {
            return ("403 Forbidden", jsonData(["ok": false, "error": "outside_sandbox"]))
        }

        let fm = FileManager.default
        let resolvedReadURL: URL? = {
            if fm.fileExists(atPath: overlayURL.path) {
                return overlayURL
            }
            if cleanRel.isEmpty { return rootURL }
            return resolveSafeFile(relativePath: cleanRel, under: rootURL, allowCaseInsensitive: true)
                ?? components.reduce(rootURL) { $0.appendingPathComponent($1) }.standardizedFileURL
        }()

        switch op {
        case "exists":
            if let readURL = resolvedReadURL, fm.fileExists(atPath: readURL.path) {
                return ("200 OK", jsonData(["ok": true, "exists": true]))
            }
            return ("200 OK", jsonData(["ok": true, "exists": false]))

        case "mkdir":
            do {
                try fm.createDirectory(at: overlayURL, withIntermediateDirectories: true)
                return ("200 OK", jsonData(["ok": true]))
            } catch {
                return ("500 Internal Server Error", jsonData(["ok": false, "error": error.localizedDescription]))
            }

        case "stat":
            guard let readURL = resolvedReadURL else {
                return ("200 OK", jsonData(["ok": false]))
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: readURL.path, isDirectory: &isDir) else {
                return ("200 OK", jsonData(["ok": false]))
            }
            let sz = (try? fm.attributesOfItem(atPath: readURL.path)[.size] as? NSNumber)?.intValue ?? 0
            return ("200 OK", jsonData(["ok": true, "isFile": !isDir.boolValue, "isDirectory": isDir.boolValue, "size": sz]))

        case "readdir":
            var names = Set<String>()
            let gameCandidate = components.reduce(rootURL) { $0.appendingPathComponent($1) }.standardizedFileURL
            for dirURL in [gameCandidate, overlayURL] {
                if let children = try? fm.contentsOfDirectory(atPath: dirURL.path) {
                    for child in children { names.insert(child) }
                }
            }
            return ("200 OK", jsonData(["ok": true, "entries": Array(names).sorted()]))

        case "readFile":
            guard let readURL = resolvedReadURL,
                  let data = try? Data(contentsOf: readURL) else {
                return ("200 OK", jsonData(["ok": false, "error": "enoent"]))
            }
            let enc = (obj["encoding"] as? String ?? "base64").lowercased()
            if enc == "utf8", let text = String(data: data, encoding: .utf8) {
                return ("200 OK", jsonData(["ok": true, "data": text]))
            }
            return ("200 OK", jsonData(["ok": true, "data": data.base64EncodedString()]))

        case "writeFile":
            let enc = (obj["encoding"] as? String ?? "utf8").lowercased()
            let strData = obj["data"] as? String ?? ""
            let writeBytes: Data
            if enc == "base64", let decoded = Data(base64Encoded: strData) {
                writeBytes = decoded
            } else {
                writeBytes = Data(strData.utf8)
            }
            do {
                try fm.createDirectory(at: overlayURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try writeBytes.write(to: overlayURL, options: .atomic)
                return ("200 OK", jsonData(["ok": true]))
            } catch {
                return ("500 Internal Server Error", jsonData(["ok": false, "error": error.localizedDescription]))
            }

        case "unlink":
            if fm.fileExists(atPath: overlayURL.path) {
                try? fm.removeItem(at: overlayURL)
            }
            return ("200 OK", jsonData(["ok": true]))

        case "rmdir":
            if overlayURL.path != nwfsRoot.path && fm.fileExists(atPath: overlayURL.path) {
                try? fm.removeItem(at: overlayURL)
            }
            return ("200 OK", jsonData(["ok": true]))

        case "appendFile":
            let enc = (obj["encoding"] as? String ?? "utf8").lowercased()
            let strData = obj["data"] as? String ?? ""
            let appendBytes: Data
            if enc == "base64", let decoded = Data(base64Encoded: strData) {
                appendBytes = decoded
            } else {
                appendBytes = Data(strData.utf8)
            }
            do {
                try fm.createDirectory(at: overlayURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                var merged = Data()
                if let readURL = resolvedReadURL, let existing = try? Data(contentsOf: readURL) {
                    merged.append(existing)
                }
                merged.append(appendBytes)
                try merged.write(to: overlayURL, options: .atomic)
                return ("200 OK", jsonData(["ok": true]))
            } catch {
                return ("500 Internal Server Error", jsonData(["ok": false, "error": error.localizedDescription]))
            }

        case "rename", "copyFile":
            let destRaw = (obj["destPath"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
            if destRaw.isEmpty || Self.containsPathTraversal(destRaw) {
                return ("403 Forbidden", jsonData(["ok": false, "error": "invalid_dest_path"]))
            }
            let destParts = destRaw.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
            let destOverlayURL = destParts.reduce(nwfsRoot) { $0.appendingPathComponent($1) }.standardizedFileURL
            guard destOverlayURL.path == nwfsRoot.path || destOverlayURL.path.hasPrefix(nwfsRoot.path + "/") else {
                return ("403 Forbidden", jsonData(["ok": false, "error": "outside_sandbox"]))
            }
            guard let srcURL = resolvedReadURL, fm.fileExists(atPath: srcURL.path) else {
                return ("200 OK", jsonData(["ok": false, "error": "enoent"]))
            }
            do {
                try fm.createDirectory(at: destOverlayURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destOverlayURL.path) {
                    try fm.removeItem(at: destOverlayURL)
                }
                if op == "rename", srcURL.path.hasPrefix(nwfsRoot.path + "/") {
                    try fm.moveItem(at: srcURL, to: destOverlayURL)
                } else {
                    try fm.copyItem(at: srcURL, to: destOverlayURL)
                    if op == "rename", fm.fileExists(atPath: overlayURL.path) {
                        try? fm.removeItem(at: overlayURL)
                    }
                }
                return ("200 OK", jsonData(["ok": true]))
            } catch {
                return ("500 Internal Server Error", jsonData(["ok": false, "error": error.localizedDescription]))
            }

        default:
            return ("400 Bad Request", jsonData(["ok": false, "error": "unsupported_op"]))
        }
    }

    private func sendSimpleResponse(
        _ conn: NWConnection,
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    public static func isStaticCacheableExtension(_ fileExtension: String) -> Bool {
        switch fileExtension.lowercased() {
        case "png", "jpg", "jpeg", "webp", "avif", "gif", "svg", "bmp",
             "mp3", "ogg", "oga", "opus", "m4a", "wav", "flac", "aac",
             "mp4", "m4v", "webm", "ogv", "mpeg", "mpg", "mkv",
             "ttf", "otf", "woff", "woff2", "ttc",
             "rpgmvp", "rpgmvm", "rpgmvo", "png_", "ogg_", "m4a_":
            return true
        default:
            return false
        }
    }

    public static func mimeType(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs", "cjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "wasm": return "application/wasm"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "mp3": return "audio/mpeg"
        case "ogg", "oga": return "audio/ogg"
        case "opus": return "audio/opus"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        case "aac": return "audio/aac"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "ogv": return "video/ogg"
        case "mpeg", "mpg": return "video/mpeg"
        case "mkv": return "video/x-matroska"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttc": return "font/collection"
        case "txt", "ks", "tjs", "scn", "csv", "glsl", "vert", "frag": return "text/plain; charset=utf-8"
        case "xml": return "application/xml; charset=utf-8"
        case "rpgmvp", "rpgmvm", "rpgmvo", "png_", "ogg_", "m4a_": return "application/octet-stream"
        default: return "application/octet-stream"
        }
    }
}
