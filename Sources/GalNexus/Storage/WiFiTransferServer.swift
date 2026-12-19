import Darwin
import Foundation
import Network

public struct ReceivedTransferFile: Identifiable, Hashable {
    public let id = UUID()
    public let fileName: String
    public let fileURL: URL
    public let sizeBytes: Int64
    public let receivedAt: Date
    public let isDirectory: Bool

    public init(
        fileName: String,
        fileURL: URL,
        sizeBytes: Int64,
        receivedAt: Date,
        isDirectory: Bool = false
    ) {
        self.fileName = fileName
        self.fileURL = fileURL
        self.sizeBytes = sizeBytes
        self.receivedAt = receivedAt
        self.isDirectory = isDirectory
    }
}

@MainActor
public final class WiFiTransferServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var activePort: UInt16 = 0
    @Published public private(set) var serverURLString: String = ""
    @Published public private(set) var webDAVURLString: String = ""
    @Published public private(set) var statusMessage: String = "未启动"
    @Published public private(set) var receivedFiles: [ReceivedTransferFile] = []

    public let inboxDirectory: URL
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "io.galnexus.wifi-transfer", qos: .utility)
    nonisolated private static let streamChunkSize = 65_536
    nonisolated private static let maxHeaderBytes = 65_536
    nonisolated private static let tempUploadPrefix = ".galupload-"

    public init(baseDirectory: URL? = nil) {
        let docs = baseDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.inboxDirectory = docs.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
        cleanupStaleTempUploads()
        refreshInboxListing()
    }

    public func start(preferredPort: UInt16 = 8080, loopbackOnly: Bool = false) {
        guard !isRunning else { return }
        try? FileManager.default.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
        if preferredPort == 0 {
            startListener(port: nil, allowFallback: false, loopbackOnly: loopbackOnly)
        } else {
            startListener(port: NWEndpoint.Port(rawValue: preferredPort), allowFallback: true, loopbackOnly: loopbackOnly)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        activePort = 0
        serverURLString = ""
        webDAVURLString = ""
        statusMessage = "已停止"
    }

    public func deleteInboxItem(_ item: ReceivedTransferFile) {
        try? FileManager.default.removeItem(at: item.fileURL)
        refreshInboxListing()
    }

    public func refreshInboxListing() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: inboxDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            receivedFiles = []
            return
        }
        receivedFiles = urls
            .filter { !$0.lastPathComponent.hasPrefix(Self.tempUploadPrefix) }
            .map { url in
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
                let isDir = vals?.isDirectory ?? false
                return ReceivedTransferFile(
                    fileName: url.lastPathComponent,
                    fileURL: url,
                    sizeBytes: isDir ? 0 : Int64(vals?.fileSize ?? 0),
                    receivedAt: vals?.contentModificationDate ?? Date(),
                    isDirectory: isDir
                )
            }
            .sorted {
                if $0.isDirectory != $1.isDirectory {
                    return $0.isDirectory && !$1.isDirectory
                }
                return $0.receivedAt > $1.receivedAt
            }
    }

    private func cleanupStaleTempUploads() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: inboxDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls where url.lastPathComponent.hasPrefix(Self.tempUploadPrefix) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func startListener(port: NWEndpoint.Port?, allowFallback: Bool, loopbackOnly: Bool = false) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener: NWListener
            if loopbackOnly {
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port ?? .any)
                newListener = try NWListener(using: params)
            } else if let port {
                newListener = try NWListener(using: params, on: port)
            } else {
                newListener = try NWListener(using: params)
            }
            listener = newListener

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let portValue = newListener.port?.rawValue ?? 8080
                        let ip = loopbackOnly ? "127.0.0.1" : (Self.currentWiFiIPv4() ?? "127.0.0.1")
                        self.isRunning = true
                        self.activePort = portValue
                        self.serverURLString = "http://\(ip):\(portValue)/"
                        self.webDAVURLString = "http://\(ip):\(portValue)/webdav/"
                        self.statusMessage = "运行中（流式上传与 WebDAV 挂载）"
                    case .failed(let err):
                        if allowFallback && port != nil {
                            newListener.cancel()
                            self.startListener(port: nil, allowFallback: false, loopbackOnly: loopbackOnly)
                        } else {
                            self.isRunning = false
                            self.activePort = 0
                            self.statusMessage = "启动失败: \(err.localizedDescription)"
                        }
                    case .cancelled:
                        self.isRunning = false
                        self.activePort = 0
                    default:
                        break
                    }
                }
            }

            let inbox = inboxDirectory
            let transferQueue = queue
            newListener.newConnectionHandler = { [weak self] conn in
                Self.handleConnection(conn, inboxDirectory: inbox, queue: transferQueue) { [weak self] in
                    Task { @MainActor in
                        self?.refreshInboxListing()
                    }
                }
            }
            newListener.start(queue: queue)
        } catch {
            if allowFallback && port != nil {
                startListener(port: nil, allowFallback: false, loopbackOnly: loopbackOnly)
            } else {
                statusMessage = "无法创建监听: \(error.localizedDescription)"
            }
        }
    }

    private struct RequestHeader {
        let method: String
        let target: String
        let headers: [String: String]
        let contentLength: Int64?
        let expectsContinue: Bool
    }

    private final class UploadWriter: @unchecked Sendable {
        let tempURL: URL
        private var fileHandle: FileHandle?
        var bytesWritten: Int64 = 0
        private var closed = false

        init(inboxDirectory: URL) throws {
            let name = "\(WiFiTransferServer.tempUploadPrefix)\(UUID().uuidString).tmp"
            self.tempURL = inboxDirectory.appendingPathComponent(name)
            guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
                throw NSError(domain: "GalNexus.WiFiTransfer", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法创建临时上传文件"])
            }
            self.fileHandle = try FileHandle(forWritingTo: tempURL)
        }

        func append(_ data: Data) throws {
            guard !data.isEmpty, !closed, let handle = fileHandle else { return }
            try handle.write(contentsOf: data)
            bytesWritten += Int64(data.count)
        }

        func close() {
            guard !closed else { return }
            closed = true
            try? fileHandle?.close()
            fileHandle = nil
        }

        func abort() {
            close()
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    private final class ConnectionState: @unchecked Sendable {
        var headerBuffer = Data()
        var writer: UploadWriter?
        var parsedHeader: RequestHeader?
    }

    nonisolated private static func handleConnection(
        _ connection: NWConnection,
        inboxDirectory: URL,
        queue: DispatchQueue,
        onFilesChanged: @escaping @Sendable () -> Void
    ) {
        connection.start(queue: queue)
        let state = ConnectionState()
        let sep = Data("\r\n\r\n".utf8)

        func abortAndCancel() {
            state.writer?.abort()
            state.writer = nil
            connection.cancel()
        }

        func finishUpload(header: RequestHeader, writer: UploadWriter) {
            writer.close()
            state.writer = nil
            let response = finalizeStreamingUpload(
                header: header,
                tempURL: writer.tempURL,
                receivedBytes: writer.bytesWritten,
                inboxDirectory: inboxDirectory,
                onFilesChanged: onFilesChanged
            )
            sendAndClose(connection, response: response)
        }

        func receiveBodyLoop(header: RequestHeader, writer: UploadWriter) {
            if let expected = header.contentLength, writer.bytesWritten >= expected {
                finishUpload(header: header, writer: writer)
                return
            }
            let remaining = header.contentLength.map { max(1, Int(min(Int64(streamChunkSize), $0 - writer.bytesWritten))) } ?? streamChunkSize
            connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                if let error {
                    _ = error
                    abortAndCancel()
                    return
                }
                if let data, !data.isEmpty {
                    let slice: Data
                    if let expected = header.contentLength {
                        let left = max(0, expected - writer.bytesWritten)
                        slice = Int64(data.count) > left ? data.prefix(Int(left)) : data
                    } else {
                        slice = data
                    }
                    do {
                        try writer.append(slice)
                    } catch {
                        writer.abort()
                        state.writer = nil
                        sendAndClose(
                            connection,
                            response: httpResponse(
                                status: "500 Internal Server Error",
                                contentType: "text/plain; charset=utf-8",
                                body: Data(error.localizedDescription.utf8)
                            )
                        )
                        return
                    }
                }
                if let expected = header.contentLength, writer.bytesWritten >= expected {
                    finishUpload(header: header, writer: writer)
                    return
                }
                if isComplete {
                    if let expected = header.contentLength, writer.bytesWritten < expected {
                        abortAndCancel()
                    } else {
                        finishUpload(header: header, writer: writer)
                    }
                    return
                }
                receiveBodyLoop(header: header, writer: writer)
            }
        }

        func beginHandlingHeader(_ header: RequestHeader, initialBody: Data) {
            state.parsedHeader = header
            state.headerBuffer.removeAll(keepingCapacity: false)

            let comps = URLComponents(string: "http://localhost\(header.target)")
            let rawPath = comps?.path ?? "/"
            let isStreamingUpload = (header.method == "PUT") || (header.method == "POST" && rawPath == "/upload")

            if isStreamingUpload {
                do {
                    let writer = try UploadWriter(inboxDirectory: inboxDirectory)
                    state.writer = writer
                    if !initialBody.isEmpty {
                        let slice: Data
                        if let expected = header.contentLength {
                            slice = Int64(initialBody.count) > expected ? initialBody.prefix(Int(expected)) : initialBody
                        } else {
                            slice = initialBody
                        }
                        try writer.append(slice)
                    }
                    if header.expectsContinue {
                        let cont = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
                        connection.send(content: cont, completion: .contentProcessed { sendErr in
                            if sendErr != nil {
                                abortAndCancel()
                                return
                            }
                            receiveBodyLoop(header: header, writer: writer)
                        })
                    } else {
                        receiveBodyLoop(header: header, writer: writer)
                    }
                } catch {
                    abortAndCancel()
                }
                return
            }

            dispatchNonUploadRequest(
                header: header,
                connection: connection,
                inboxDirectory: inboxDirectory,
                onFilesChanged: onFilesChanged
            )
        }

        func receiveHeaderLoop() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: streamChunkSize) { data, _, isComplete, error in
                if let error {
                    _ = error
                    abortAndCancel()
                    return
                }
                if let data, !data.isEmpty {
                    state.headerBuffer.append(data)
                    if let headerEnd = state.headerBuffer.range(of: sep) {
                        let headerData = state.headerBuffer.subdata(in: 0..<headerEnd.lowerBound)
                        guard let parsed = parseHeader(headerData) else {
                            sendAndClose(
                                connection,
                                response: httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
                            )
                            return
                        }
                        let initialBody = headerEnd.upperBound < state.headerBuffer.count
                            ? state.headerBuffer.subdata(in: headerEnd.upperBound..<state.headerBuffer.count)
                            : Data()
                        beginHandlingHeader(parsed, initialBody: initialBody)
                        return
                    }
                    if state.headerBuffer.count > maxHeaderBytes {
                        sendAndClose(
                            connection,
                            response: httpResponse(status: "431 Request Header Fields Too Large", contentType: "text/plain", body: Data())
                        )
                        return
                    }
                }
                if isComplete {
                    abortAndCancel()
                    return
                }
                receiveHeaderLoop()
            }
        }

        receiveHeaderLoop()
    }

    nonisolated private static func parseHeader(_ headerData: Data) -> RequestHeader? {
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { return nil }
        let parts = reqLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }

        let contentLength: Int64? = headers["content-length"].flatMap { Int64($0) }.map { max(0, $0) }
        let expectsContinue = headers["expect"]?.lowercased().contains("100-continue") == true
        return RequestHeader(
            method: String(parts[0]).uppercased(),
            target: String(parts[1]),
            headers: headers,
            contentLength: contentLength,
            expectsContinue: expectsContinue
        )
    }

    nonisolated private static func resolveSafeInboxURL(inboxDirectory: URL, relativePath: String) -> URL? {
        let base = inboxDirectory.standardizedFileURL
        let candidate = relativePath.isEmpty ? base : base.appendingPathComponent(relativePath).standardizedFileURL
        let basePath = base.path
        let candPath = candidate.path
        if candPath == basePath || candPath.hasPrefix(basePath + "/") {
            return candidate
        }
        return nil
    }

    nonisolated private static func finalizeStreamingUpload(
        header: RequestHeader,
        tempURL: URL,
        receivedBytes: Int64,
        inboxDirectory: URL,
        onFilesChanged: @escaping @Sendable () -> Void
    ) -> Data {
        let fm = FileManager.default
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        let comps = URLComponents(string: "http://localhost\(header.target)")
        let rawPath = comps?.path ?? "/"

        if header.method == "POST" && rawPath == "/upload" {
            let queryName = comps?.queryItems?.first(where: { $0.name == "filename" })?.value
            let headerName = header.headers["x-file-name"]?.removingPercentEncoding
            var targetFileName = sanitizeFileName(queryName ?? headerName ?? "")
            var finalBytes: Int64 = receivedBytes

            if let ct = header.headers["content-type"], ct.lowercased().contains("multipart/form-data"),
               let boundaryRange = ct.range(of: "boundary=", options: .caseInsensitive) {
                var boundary = String(ct[boundaryRange.upperBound...])
                if let semi = boundary.firstIndex(of: ";") {
                    boundary = String(boundary[..<semi])
                }
                boundary = boundary.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                let extractedURL = inboxDirectory.appendingPathComponent("\(tempUploadPrefix)mp-\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: extractedURL) }

                do {
                    let result = try extractMultipartFileStreaming(
                        from: tempURL,
                        to: extractedURL,
                        boundary: boundary
                    )
                    if targetFileName.isEmpty, let mpName = result.filename, !mpName.isEmpty {
                        targetFileName = sanitizeFileName(mpName)
                    }
                    if targetFileName.isEmpty {
                        targetFileName = "upload-\(Int(Date().timeIntervalSince1970)).bin"
                    }
                    guard let destURL = resolveSafeInboxURL(inboxDirectory: inboxDirectory, relativePath: targetFileName) else {
                        return httpResponse(status: "403 Forbidden", contentType: "text/plain", body: Data("Invalid path".utf8))
                    }
                    if fm.fileExists(atPath: destURL.path) {
                        try fm.removeItem(at: destURL)
                    }
                    try fm.moveItem(at: extractedURL, to: destURL)
                    finalBytes = result.bytesWritten
                    onFilesChanged()
                    let okJSON = jsonOKUpload(filename: targetFileName, bytes: finalBytes)
                    return httpResponse(status: "200 OK", contentType: "application/json", body: okJSON)
                } catch {
                    return httpResponse(status: "500 Internal Server Error", contentType: "text/plain; charset=utf-8", body: Data(error.localizedDescription.utf8))
                }
            }

            if targetFileName.isEmpty {
                targetFileName = "upload-\(Int(Date().timeIntervalSince1970)).bin"
            }
            guard let destURL = resolveSafeInboxURL(inboxDirectory: inboxDirectory, relativePath: targetFileName) else {
                return httpResponse(status: "403 Forbidden", contentType: "text/plain", body: Data("Invalid path".utf8))
            }
            do {
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.moveItem(at: tempURL, to: destURL)
                onFilesChanged()
                let okJSON = jsonOKUpload(filename: targetFileName, bytes: finalBytes)
                return httpResponse(status: "200 OK", contentType: "application/json", body: okJSON)
            } catch {
                return httpResponse(status: "500 Internal Server Error", contentType: "text/plain; charset=utf-8", body: Data(error.localizedDescription.utf8))
            }
        }

        // WebDAV PUT
        let cleanRel = sanitizeRelativePath(rawPath)
        let davRel = cleanRel.hasPrefix("webdav/") ? String(cleanRel.dropFirst("webdav/".count)) : (cleanRel == "webdav" ? "" : cleanRel)
        guard !davRel.isEmpty,
              let targetURL = resolveSafeInboxURL(inboxDirectory: inboxDirectory, relativePath: davRel) else {
            return httpResponse(status: "403 Forbidden", contentType: "text/plain", body: Data("Forbidden".utf8))
        }
        do {
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: targetURL.path) {
                try fm.removeItem(at: targetURL)
            }
            try fm.moveItem(at: tempURL, to: targetURL)
            onFilesChanged()
            return httpResponse(status: "201 Created", contentType: "text/plain", body: Data())
        } catch {
            return httpResponse(status: "500 Internal Server Error", contentType: "text/plain; charset=utf-8", body: Data(error.localizedDescription.utf8))
        }
    }

    nonisolated private static func jsonOKUpload(filename: String, bytes: Int64) -> Data {
        let obj: [String: Any] = ["ok": true, "filename": filename, "bytes": bytes]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [])) ?? Data("{\"ok\":true}".utf8)
    }

    nonisolated private static func dispatchNonUploadRequest(
        header: RequestHeader,
        connection: NWConnection,
        inboxDirectory: URL,
        onFilesChanged: @escaping @Sendable () -> Void
    ) {
        let comps = URLComponents(string: "http://localhost\(header.target)")
        let rawPath = comps?.path ?? "/"
        let cleanRel = sanitizeRelativePath(rawPath)

        // Browser Web UI
        if header.method == "GET" && (rawPath == "/" || rawPath == "/index.html") {
            let html = uploadWebPageHTML(inboxDirectory: inboxDirectory)
            sendAndClose(connection, response: httpResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8)))
            return
        }

        let davRel = cleanRel.hasPrefix("webdav/") ? String(cleanRel.dropFirst("webdav/".count)) : (cleanRel == "webdav" ? "" : cleanRel)
        guard let targetURL = resolveSafeInboxURL(inboxDirectory: inboxDirectory, relativePath: davRel) else {
            sendAndClose(connection, response: httpResponse(status: "403 Forbidden", contentType: "text/plain", body: Data("Forbidden".utf8)))
            return
        }

        switch header.method {
        case "OPTIONS":
            sendAndClose(
                connection,
                response: httpResponse(
                    status: "200 OK",
                    contentType: "text/plain",
                    extraHeaders: [
                        "DAV": "1, 2",
                        "Allow": "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, MKCOL",
                        "MS-Author-Via": "DAV"
                    ],
                    body: Data()
                )
            )

        case "PROPFIND":
            let xml = buildPropfindXML(targetURL: targetURL, requestPath: rawPath)
            sendAndClose(connection, response: httpResponse(status: "207 Multi-Status", contentType: "application/xml; charset=utf-8", body: Data(xml.utf8)))

        case "MKCOL":
            do {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                onFilesChanged()
                sendAndClose(connection, response: httpResponse(status: "201 Created", contentType: "text/plain", body: Data()))
            } catch {
                sendAndClose(connection, response: httpResponse(status: "405 Method Not Allowed", contentType: "text/plain", body: Data()))
            }

        case "DELETE":
            guard targetURL.standardizedFileURL.path != inboxDirectory.standardizedFileURL.path else {
                sendAndClose(connection, response: httpResponse(status: "403 Forbidden", contentType: "text/plain", body: Data()))
                return
            }
            do {
                try FileManager.default.removeItem(at: targetURL)
                onFilesChanged()
                sendAndClose(connection, response: httpResponse(status: "204 No Content", contentType: "text/plain", body: Data()))
            } catch {
                sendAndClose(connection, response: httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data()))
            }

        case "GET", "HEAD":
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir),
                  !isDir.boolValue,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path),
                  let fileSize = (attrs[.size] as? NSNumber)?.int64Value else {
                sendAndClose(connection, response: httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8)))
                return
            }
            if header.method == "HEAD" {
                sendAndClose(
                    connection,
                    response: httpResponse(
                        status: "200 OK",
                        contentType: "application/octet-stream",
                        body: Data(),
                        overrideLength: fileSize
                    )
                )
                return
            }
            streamFileResponse(connection: connection, fileURL: targetURL, fileSize: fileSize)

        default:
            sendAndClose(connection, response: httpResponse(status: "405 Method Not Allowed", contentType: "text/plain", body: Data()))
        }
    }

    nonisolated private static func streamFileResponse(connection: NWConnection, fileURL: URL, fileSize: Int64) {
        guard let reader = try? FileHandle(forReadingFrom: fileURL) else {
            sendAndClose(connection, response: httpResponse(status: "500 Internal Server Error", contentType: "text/plain", body: Data()))
            return
        }
        let headerStr = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(fileSize)\r\nConnection: close\r\n\r\n"
        func pumpNextChunk() {
            let chunk: Data
            do {
                chunk = try reader.read(upToCount: streamChunkSize) ?? Data()
            } catch {
                try? reader.close()
                connection.cancel()
                return
            }
            if chunk.isEmpty {
                try? reader.close()
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }
            connection.send(content: chunk, completion: .contentProcessed { err in
                if err != nil {
                    try? reader.close()
                    connection.cancel()
                    return
                }
                pumpNextChunk()
            })
        }

        connection.send(content: Data(headerStr.utf8), completion: .contentProcessed { err in
            if err != nil {
                try? reader.close()
                connection.cancel()
                return
            }
            pumpNextChunk()
        })
    }

    nonisolated private static func extractMultipartFileStreaming(
        from sourceURL: URL,
        to destURL: URL,
        boundary: String
    ) throws -> (filename: String?, bytesWritten: Int64) {
        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }

        let totalSize = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let headReadLen = Int(min(totalSize, Int64(maxHeaderBytes)))
        let headData = try reader.read(upToCount: headReadLen) ?? Data()

        let marker = Data("--\(boundary)".utf8)
        let headerSep = Data("\r\n\r\n".utf8)
        guard let first = headData.range(of: marker),
              let hdrEnd = headData.range(of: headerSep, in: first.upperBound..<headData.count) else {
            throw NSError(domain: "GalNexus.WiFiTransfer", code: -2, userInfo: [NSLocalizedDescriptionKey: "无效的 multipart 上传格式"])
        }

        let hdrData = headData.subdata(in: first.upperBound..<hdrEnd.lowerBound)
        let hdrStr = String(data: hdrData, encoding: .utf8) ?? ""
        var filename: String?
        if let fnStart = hdrStr.range(of: "filename=\"") {
            let tail = hdrStr[fnStart.upperBound...]
            if let fnEnd = tail.firstIndex(of: "\"") {
                filename = String(tail[..<fnEnd])
            }
        }

        let payloadStartOffset = Int64(hdrEnd.upperBound)
        let endMarker = Data("\r\n--\(boundary)".utf8)

        guard FileManager.default.createFile(atPath: destURL.path, contents: nil) else {
            throw NSError(domain: "GalNexus.WiFiTransfer", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法创建目标文件"])
        }
        let writer = try FileHandle(forWritingTo: destURL)
        defer { try? writer.close() }

        try reader.seek(toOffset: UInt64(payloadStartOffset))
        var carry = Data()
        var written: Int64 = 0
        let overlap = endMarker.count

        while true {
            let chunk = try reader.read(upToCount: streamChunkSize) ?? Data()
            if chunk.isEmpty {
                if let endRange = carry.range(of: endMarker) {
                    let tail = carry.subdata(in: 0..<endRange.lowerBound)
                    if !tail.isEmpty {
                        try writer.write(contentsOf: tail)
                        written += Int64(tail.count)
                    }
                } else if !carry.isEmpty {
                    try writer.write(contentsOf: carry)
                    written += Int64(carry.count)
                }
                break
            }

            carry.append(chunk)
            if let endRange = carry.range(of: endMarker) {
                let tail = carry.subdata(in: 0..<endRange.lowerBound)
                if !tail.isEmpty {
                    try writer.write(contentsOf: tail)
                    written += Int64(tail.count)
                }
                break
            }

            if carry.count > overlap {
                let flushCount = carry.count - overlap
                let flushSlice = carry.subdata(in: 0..<flushCount)
                try writer.write(contentsOf: flushSlice)
                written += Int64(flushSlice.count)
                carry.removeFirst(flushCount)
            }
        }

        return (filename, written)
    }

    nonisolated private static func buildPropfindXML(targetURL: URL, requestPath: String) -> String {
        let fm = FileManager.default
        let normalizedReq = requestPath.hasSuffix("/") ? requestPath : "\(requestPath)/"
        var responses = ""

        func appendEntry(href: String, url: URL, isDir: Bool) {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = vals?.fileSize ?? 0
            let escapedHref = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? href
            responses += """
            <D:response>
              <D:href>\(escapedHref)</D:href>
              <D:propstat>
                <D:prop>
                  \(isDir ? "<D:resourcetype><D:collection/></D:resourcetype>" : "<D:resourcetype/><D:getcontentlength>\(size)</D:getcontentlength>")
                </D:prop>
                <D:status>HTTP/1.1 200 OK</D:status>
              </D:propstat>
            </D:response>
            """
        }

        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: targetURL.path, isDirectory: &isDir)
        if exists {
            appendEntry(href: normalizedReq, url: targetURL, isDir: isDir.boolValue)
            if isDir.boolValue,
               let children = try? fm.contentsOfDirectory(at: targetURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for child in children where !child.lastPathComponent.hasPrefix(tempUploadPrefix) {
                    let childIsDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    appendEntry(href: "\(normalizedReq)\(child.lastPathComponent)\(childIsDir ? "/" : "")", url: child, isDir: childIsDir)
                }
            }
        }
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">\(responses)</D:multistatus>"
    }

    nonisolated private static func uploadWebPageHTML(inboxDirectory: URL) -> String {
        let items = (try? FileManager.default.contentsOfDirectory(at: inboxDirectory, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let rows = items
            .filter { !$0.lastPathComponent.hasPrefix(tempUploadPrefix) }
            .map { url -> String in
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if vals?.isDirectory == true {
                    return "<li>[文件夹] \(url.lastPathComponent)</li>"
                }
                let sz = vals?.fileSize ?? 0
                let mb = String(format: "%.2f", Double(sz) / 1048576.0)
                return "<li>\(url.lastPathComponent) (\(mb) MB)</li>"
            }.joined()
        return """
        <!doctype html>
        <html lang="zh-CN">
        <head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>GalNexus Wi-Fi 传包</title>
        <style>
          body{font-family:-apple-system,sans-serif;background:#0f1221;color:#eef2ff;margin:0;padding:24px;max-width:720px}
          .card{background:#181c33;border:1px solid #2b335c;border-radius:14px;padding:20px;margin-bottom:16px}
          button{background:#4f7dff;color:#fff;border:0;border-radius:10px;padding:12px 18px;font-size:16px;cursor:pointer}
          progress{width:100%;height:14px;margin-top:12px}
        </style></head>
        <body>
          <div class="card">
            <h2>GalNexus 局域网传包中心（流式低内存版）</h2>
            <p>支持直接上传 <code>.zip / .rar / .7z / .apk</code> 大型游戏包，或通过 WebDAV (<code>/webdav/</code>) 挂载传输整文件夹。</p>
            <input id="file" type="file" multiple />
            <button onclick="upload()">开始上传</button>
            <progress id="prog" value="0" max="100"></progress>
            <p id="status"></p>
          </div>
          <div class="card"><h3>Inbox 当前内容</h3><ul>\(rows)</ul></div>
          <script>
            async function upload(){
              const input=document.getElementById('file');
              const st=document.getElementById('status');
              const prog=document.getElementById('prog');
              for(const f of input.files){
                st.textContent='正在上传: '+f.name;
                await new Promise((res,rej)=>{
                  const xhr=new XMLHttpRequest();
                  xhr.open('POST','/upload?filename='+encodeURIComponent(f.name));
                  xhr.upload.onprogress=e=>{if(e.lengthComputable)prog.value=Math.round(e.loaded*100/e.total)};
                  xhr.onload=()=>xhr.status<300?res():rej(xhr.statusText);
                  xhr.onerror=()=>rej('网络错误');
                  xhr.send(f);
                });
              }
              st.textContent='全部上传完成！请在 App 内点击导入。';
              location.reload();
            }
          </script>
        </body></html>
        """
    }

    nonisolated private static func sanitizeRelativePath(_ raw: String) -> String {
        let decoded = raw.removingPercentEncoding ?? raw
        let parts = decoded.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.joined(separator: "/")
    }

    nonisolated private static func sanitizeFileName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        return base.replacingOccurrences(of: "..", with: "_")
    }

    nonisolated private static func httpResponse(
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data,
        overrideLength: Int64? = nil
    ) -> Data {
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(overrideLength ?? Int64(body.count))\r\nConnection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }

    nonisolated private static func sendAndClose(_ conn: NWConnection, response: Data) {
        conn.send(content: response, completion: .contentProcessed { _ in
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        })
    }

    nonisolated public static func currentWiFiIPv4() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let firstAddr = addrs else { return nil }
        defer { freeifaddrs(addrs) }

        var fallback: String?
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let iface = ptr.pointee
            let family = iface.ifa_addr.pointee.sa_family
            guard family == UInt8(AF_INET) else { continue }
            let name = String(cString: iface.ifa_name)
            var addr = iface.ifa_addr.pointee
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(&addr, socklen_t(iface.ifa_addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if ip.hasPrefix("127.") { continue }
            if name == "en0" { return ip }
            if name.hasPrefix("en") && fallback == nil { fallback = ip }
        }
        return fallback
    }
}
