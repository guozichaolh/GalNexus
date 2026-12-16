import Foundation
import GalCoreABI

public enum CleanMappedFileError: LocalizedError {
    case openFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let path):
            return "无法建立只读 Clean mmap 映射: \(path)"
        }
    }
}

/*
 * Read-only clean page file mapper backed by GalCoreABI's mmap(PROT_READ, MAP_PRIVATE).
 * Guarantees large VN archives (.xp3, .rpa, .pfs, .apk, .obb) and audio streams stay
 * outside dirty phys_footprint on 4GB RAM iOS devices.
 */
public final class CleanMappedFile {
    private var region = gal_mmap_region_t()
    public let fileURL: URL

    public var byteCount: Int {
        Int(region.size)
    }

    public var isMapped: Bool {
        region.is_mapped
    }

    public init(url: URL) throws {
        self.fileURL = url
        let rc = url.path.withCString { cPath in
            gal_mmap_open_readonly(cPath, &region)
        }
        if rc != GAL_OK {
            throw CleanMappedFileError.openFailed(url.lastPathComponent)
        }
    }

    deinit {
        close()
    }

    public func advise(_ advice: gal_mmap_advice_t, offset: Int = 0, length: Int = 0) {
        guard region.is_mapped else { return }
        gal_mmap_advise(&region, max(0, offset), max(0, length), advice)
    }

    public func dropCleanPages() {
        guard region.is_mapped, region.size > 0 else { return }
        gal_mmap_advise(&region, 0, region.size, GAL_MMAP_ADVICE_DONTNEED)
    }

    public func slice(offset: Int, length: Int) -> Data? {
        guard region.is_mapped, offset >= 0, length >= 0, offset + length <= Int(region.size) else {
            return nil
        }
        if length == 0 {
            return Data()
        }
        guard let base = region.data else { return nil }
        return Data(bytes: base.advanced(by: offset), count: length)
    }

    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        guard region.is_mapped, let base = region.data, region.size > 0 else {
            return try body(UnsafeRawBufferPointer(start: nil, count: 0))
        }
        return try body(UnsafeRawBufferPointer(start: base, count: Int(region.size)))
    }

    public func close() {
        if region.is_mapped {
            gal_mmap_close(&region)
        }
    }
}
