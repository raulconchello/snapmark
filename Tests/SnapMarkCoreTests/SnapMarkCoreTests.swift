import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SnapMarkCore

private func makeSolidImage(width: Int, height: Int, r: UInt8 = 240, g: UInt8 = 240, b: UInt8 = 240) -> CGImage {
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: 255, count: width * height * bytesPerPixel)
    for i in stride(from: 0, to: pixels.count, by: 4) {
        pixels[i] = r
        pixels[i + 1] = g
        pixels[i + 2] = b
        pixels[i + 3] = 255
    }
    let data = Data(pixels)
    let provider = CGDataProvider(data: data as CFData)!
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )!
}

@Test func editorDocumentUndoRedoAndCropTransform() {
    let img = makeSolidImage(width: 400, height: 300)
    let doc = EditorDocument(image: img)

    let rectAnn = Annotation(
        kind: .rectangle(rect: CGRect(x: 100, y: 80, width: 120, height: 90)),
        color: .coralRed,
        lineWidth: 6
    )
    doc.addAnnotation(rectAnn)
    #expect(doc.annotations.count == 1)
    #expect(doc.canUndo)

    let cropped = doc.applyCrop(CGRect(x: 50, y: 40, width: 200, height: 150))
    #expect(cropped)
    #expect(doc.imageSize == CGSize(width: 200, height: 150))
    if case .rectangle(let shifted) = doc.annotations[0].kind {
        #expect(shifted == CGRect(x: 50, y: 40, width: 120, height: 90))
    } else {
        Issue.record("Expected shifted rectangle annotation")
    }

    #expect(doc.undo())
    #expect(doc.imageSize == CGSize(width: 400, height: 300))
    if case .rectangle(let restored) = doc.annotations[0].kind {
        #expect(restored == CGRect(x: 100, y: 80, width: 120, height: 90))
    } else {
        Issue.record("Expected restored rectangle annotation")
    }

    #expect(doc.redo())
    #expect(doc.imageSize == CGSize(width: 200, height: 150))
}

@Test func canvasRendererDrawsAnnotationsAndEncodesPNG() {
    let base = makeSolidImage(width: 300, height: 200, r: 250, g: 250, b: 250)
    let annotations: [Annotation] = [
        Annotation(
            kind: .freehand(points: [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 45), CGPoint(x: 110, y: 30)]),
            color: .coralRed,
            lineWidth: 6
        ),
        Annotation(
            kind: .arrow(start: CGPoint(x: 30, y: 150), end: CGPoint(x: 160, y: 100)),
            color: .electricBlue,
            lineWidth: 6
        ),
        Annotation(
            kind: .rectangle(rect: CGRect(x: 170, y: 30, width: 90, height: 60)),
            color: .emeraldGreen,
            lineWidth: 5
        ),
        Annotation(
            kind: .ellipse(rect: CGRect(x: 180, y: 110, width: 80, height: 60)),
            color: .amberYellow,
            lineWidth: 5
        ),
        Annotation(
            kind: .text(origin: CGPoint(x: 40, y: 70), text: "Look here!"),
            color: .coralRed,
            lineWidth: 5,
            fontSize: 24
        ),
    ]

    let rendered = CanvasRenderer.renderImage(baseImage: base, annotations: annotations)
    #expect(rendered != nil)
    #expect(rendered?.width == 300)
    #expect(rendered?.height == 200)

    let png = rendered.flatMap { CanvasRenderer.encodePNG(image: $0) }
    #expect(png != nil)
    #expect((png?.count ?? 0) > 200)

    if let png,
       let source = CGImageSourceCreateWithData(png as CFData, nil),
       let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) {
        #expect(decoded.width == 300)
        #expect(decoded.height == 200)
    } else {
        Issue.record("Failed to decode rendered PNG")
    }
}

@Test func screenshotStoreFindsOverwritesAndTagsMetadata() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("snapmark-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = ScreenshotStore(directory: tempDir)
    let png1 = CanvasRenderer.encodePNG(image: makeSolidImage(width: 64, height: 64, r: 200, g: 100, b: 100))!
    let png2 = CanvasRenderer.encodePNG(image: makeSolidImage(width: 64, height: 64, r: 100, g: 200, b: 100))!
    let pngEdited = CanvasRenderer.encodePNG(image: makeSolidImage(width: 80, height: 80, r: 50, g: 50, b: 220))!

    let oldURL = tempDir.appendingPathComponent("Screenshot 2026-11-27 at 10.00.00.png")
    let newURL = tempDir.appendingPathComponent("Screenshot 2026-11-27 at 11.00.00.png")
    try png1.write(to: oldURL)
    store.ensureScreenCaptureMetadata(at: oldURL)
    try FileManager.default.setAttributes(
        [.creationDate: Date(timeIntervalSince1970: 1_700_000_000)],
        ofItemAtPath: oldURL.path
    )

    try png2.write(to: newURL)
    store.ensureScreenCaptureMetadata(at: newURL)
    try FileManager.default.setAttributes(
        [.creationDate: Date(timeIntervalSince1970: 1_700_003_600)],
        ofItemAtPath: newURL.path
    )

    #expect(store.hasScreenCaptureMetadata(at: newURL))
    #expect(store.findLatestScreenshot()?.standardizedFileURL == newURL.standardizedFileURL)

    let inPlace = try store.saveEditedScreenshot(pngData: pngEdited, sourceURL: newURL, alwaysCreateNew: false)
    #expect(inPlace.overwrittenInPlace)
    #expect(inPlace.url.standardizedFileURL == newURL.standardizedFileURL)
    #expect(store.hasScreenCaptureMetadata(at: inPlace.url))
    let loaded = CanvasRenderer.loadCGImage(from: inPlace.url)
    #expect(loaded?.width == 80)

    let externalURL = tempDir.appendingPathComponent("photo-from-downloads.png")
    try png1.write(to: externalURL)
    let created = try store.saveEditedScreenshot(
        pngData: pngEdited,
        sourceURL: externalURL,
        alwaysCreateNew: false,
        now: Date(timeIntervalSince1970: 1_800_000_000)
    )
    #expect(!created.overwrittenInPlace)
    #expect(created.url.lastPathComponent.hasPrefix("Screenshot "))
    #expect(store.hasScreenCaptureMetadata(at: created.url))
    #expect(store.findLatestScreenshot()?.standardizedFileURL == created.url.standardizedFileURL)
}

@Test func shortcutConfigDisplayAndPersistence() {
    let defaultShortcut = ShortcutConfig.defaultOpenShortcut
    #expect(defaultShortcut.displayString == "⌥⌘O")
    #expect(defaultShortcut.hasRequiredModifier)

    let suiteName = "com.raulconchello.snapmark.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(SnapMarkPreferences.loadShortcut(from: defaults) == .defaultOpenShortcut)
    let custom = ShortcutConfig(keyCode: 1, modifiers: ShortcutConfig.cmdFlag | ShortcutConfig.shiftFlag)
    #expect(custom.displayString == "⇧⌘S")
    SnapMarkPreferences.saveShortcut(custom, to: defaults)
    #expect(SnapMarkPreferences.loadShortcut(from: defaults) == custom)
}
