import Darwin
import Foundation

public struct SaveResult: Equatable, Sendable {
    public let url: URL
    public let overwrittenInPlace: Bool

    public init(url: URL, overwrittenInPlace: Bool) {
        self.url = url
        self.overwrittenInPlace = overwrittenInPlace
    }
}

public enum ScreenshotStoreError: Error, LocalizedError {
    case directoryUnavailable(URL)
    case writeFailed(URL, String)

    public var errorDescription: String? {
        switch self {
        case .directoryUnavailable(let url):
            "Screenshot folder unavailable: \(url.path)"
        case .writeFailed(let url, let message):
            "Failed to write screenshot to \(url.path): \(message)"
        }
    }
}

public struct ScreenshotStore: Sendable {
    public static let screenCaptureAttr = "com.apple.metadata:kMDItemIsScreenCapture"
    public static let screenCaptureTypeAttr = "com.apple.metadata:kMDItemScreenCaptureType"
    private static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "tiff", "heic", "webp"]

    private let overrideDirectory: URL?

    public init(directory: URL? = nil) {
        self.overrideDirectory = directory
    }

    /// Resolves the macOS screenshot save folder (`com.apple.screencapture location`, defaulting to `~/Desktop`).
    public func screenshotDirectory() -> URL {
        if let overrideDirectory {
            return overrideDirectory
        }
        if let rawLocation = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
           !rawLocation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (rawLocation as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    public func hasScreenCaptureMetadata(at url: URL) -> Bool {
        let path = url.path
        let length = getxattr(path, Self.screenCaptureAttr, nil, 0, 0, 0)
        guard length > 0 else { return false }
        var buffer = Data(count: length)
        let read = buffer.withUnsafeMutableBytes { ptr in
            getxattr(path, Self.screenCaptureAttr, ptr.baseAddress, length, 0, 0)
        }
        guard read == length else { return false }
        if let plist = try? PropertyListSerialization.propertyList(from: buffer, format: nil),
           let flag = plist as? Bool {
            return flag
        }
        if let plist = try? PropertyListSerialization.propertyList(from: buffer, format: nil),
           let num = plist as? NSNumber {
            return num.boolValue
        }
        return false
    }

    public func ensureScreenCaptureMetadata(at url: URL) {
        let path = url.path
        if let trueData = try? PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0) {
            _ = trueData.withUnsafeBytes { ptr in
                setxattr(path, Self.screenCaptureAttr, ptr.baseAddress, trueData.count, 0, 0)
            }
        }
        if let typeData = try? PropertyListSerialization.data(
            fromPropertyList: "selection",
            format: .binary,
            options: 0
        ) {
            _ = typeData.withUnsafeBytes { ptr in
                setxattr(path, Self.screenCaptureTypeAttr, ptr.baseAddress, typeData.count, 0, 0)
            }
        }
    }

    private func isLikelyScreenshotFilename(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("screenshot")
            || lower.hasPrefix("screen shot")
            || lower.hasPrefix("captura de pantalla")
            || lower.hasPrefix("bildschirmfoto")
    }

    /// Returns recent screenshots ordered newest-first by creation date (matching Raycast's `kMDItemFSCreationDate` sort).
    public func recentScreenshots(limit: Int = 10) -> [URL] {
        let dir = screenshotDirectory()
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .creationDateKey,
            .contentModificationDateKey,
            .isHiddenKey,
        ]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]
        ) else {
            return []
        }

        struct Candidate {
            let url: URL
            let created: Date
            let modified: Date
            let tagged: Bool
        }

        var taggedCandidates: [Candidate] = []
        var namedCandidates: [Candidate] = []

        for url in entries {
            let ext = url.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }

            let created = values.creationDate ?? values.contentModificationDate ?? .distantPast
            let modified = values.contentModificationDate ?? created

            if hasScreenCaptureMetadata(at: url) {
                taggedCandidates.append(Candidate(url: url, created: created, modified: modified, tagged: true))
            } else if isLikelyScreenshotFilename(url.lastPathComponent) {
                namedCandidates.append(Candidate(url: url, created: created, modified: modified, tagged: false))
            }
        }

        let chosen = taggedCandidates.isEmpty ? namedCandidates : taggedCandidates
        let sorted = chosen.sorted { lhs, rhs in
            if lhs.created != rhs.created {
                return lhs.created > rhs.created
            }
            if lhs.modified != rhs.modified {
                return lhs.modified > rhs.modified
            }
            return lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }
        return Array(sorted.prefix(max(1, limit)).map(\.url))
    }

    public func findLatestScreenshot() -> URL? {
        recentScreenshots(limit: 1).first
    }

    public func makeScreenshotURL(date: Date = Date()) -> URL {
        let dir = screenshotDirectory()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let baseName = "Screenshot \(formatter.string(from: date))"

        var candidate = dir.appendingPathComponent("\(baseName).png")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName) (\(suffix)).png")
            suffix += 1
        }
        return candidate
    }

    /// Saves the edited PNG so that "Paste Latest Screenshot" (e.g. Raycast Opt+Cmd+P) immediately pastes it.
    /// - If `sourceURL` is already the newest screenshot (and `alwaysCreateNew` is false), overwrites it in place
    ///   while preserving `kMDItemIsScreenCapture` metadata and updating its modification timestamp.
    /// - Otherwise writes a new timestamped screenshot file in the screenshot folder with `kMDItemIsScreenCapture`
    ///   set before the file appears in the directory so Spotlight & Raycast pick it up immediately.
    public func saveEditedScreenshot(
        pngData: Data,
        sourceURL: URL?,
        alwaysCreateNew: Bool = false,
        now: Date = Date()
    ) throws -> SaveResult {
        let dir = screenshotDirectory()
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) || !isDir.boolValue {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw ScreenshotStoreError.directoryUnavailable(dir)
            }
        }

        let latest = findLatestScreenshot()
        if !alwaysCreateNew,
           let sourceURL,
           let latest,
           sourceURL.standardizedFileURL == latest.standardizedFileURL,
           FileManager.default.fileExists(atPath: sourceURL.path) {
            do {
                // Direct overwrite preserves inode and existing Finder/Spotlight metadata.
                try pngData.write(to: sourceURL, options: [])
                ensureScreenCaptureMetadata(at: sourceURL)
                try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: sourceURL.path)
                return SaveResult(url: sourceURL, overwrittenInPlace: true)
            } catch {
                throw ScreenshotStoreError.writeFailed(sourceURL, error.localizedDescription)
            }
        }

        // Write to a hidden temp file in the same directory, attach kMDItemIsScreenCapture BEFORE moving
        // into place so FSEvents & Spotlight see the screenshot metadata on the very first event.
        let targetURL = makeScreenshotURL(date: now)
        let tempURL = dir.appendingPathComponent(".snapmark-tmp-\(UUID().uuidString).png")
        do {
            try pngData.write(to: tempURL, options: [])
            ensureScreenCaptureMetadata(at: tempURL)
            try? FileManager.default.setAttributes(
                [.creationDate: now, .modificationDate: now],
                ofItemAtPath: tempURL.path
            )
            try FileManager.default.moveItem(at: tempURL, to: targetURL)
            return SaveResult(url: targetURL, overwrittenInPlace: false)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw ScreenshotStoreError.writeFailed(targetURL, error.localizedDescription)
        }
    }
}
