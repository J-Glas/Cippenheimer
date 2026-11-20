import AppKit
import CoreText
import Foundation
import ImageIO
import ObjectiveC
import QuartzCore
import UniformTypeIdentifiers

// MARK: - Thumbnail generation and caching

/// Generates and caches small previews for clipboard items.
///
/// The cache is a process-wide, thread-safe facade around:
/// - an in-memory `NSCache` limited by count and pixel cost, and
/// - a bounded on-disk PNG cache at
///   `~/Library/Caches/io.github.cippenheimer.app/thumbnails/`.
///
/// Generation never touches the network. URL favicons are used only when the
/// clipboard entry already has `faviconData`; otherwise a deterministic monogram
/// tile is drawn locally. File thumbnails use `NSWorkspace` icons, and colors are
/// rendered as a bordered swatch.
///
/// Completions are always delivered on the main queue, even when the answer comes
/// from the in-memory or disk cache, so callers can update AppKit views directly.
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    /// Bump when rendering changes so old disk entries stop being reused.
    static let rendererVersion = 1

    /// Default disk location for rendered thumbnails.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("io.github.cippenheimer.app", isDirectory: true)
            .appendingPathComponent("thumbnails", isDirectory: true)
    }

    let directory: URL
    let maximumDiskBytes: Int

    private let memoryCache = NSCache<NSString, NSImage>()
    private let workQueue = DispatchQueue(
        label: "io.github.cippenheimer.app.thumbnails",
        qos: .utility,
        attributes: .concurrent
    )
    private let stateLock = NSLock()

    /// Maps a content token (content hash or item UUID) to every cache key that
    /// was produced for that item. Used by `invalidate(item:)`.
    private var keyRegistry: [String: Set<String>] = [:]
    /// Coalesces concurrent requests for the same key.
    private var inFlight: [String: [(NSImage?) -> Void]] = [:]
    private var diskWriteCount = 0

    private static let pngType = UTType.png.identifier as CFString

    init(
        directory: URL = ThumbnailCache.defaultDirectory,
        memoryCountLimit: Int = 400,
        memoryCostLimit: Int = 64 * 1024 * 1024,
        maximumDiskBytes: Int = 64 * 1024 * 1024
    ) {
        self.directory = directory
        self.maximumDiskBytes = max(8 * 1024 * 1024, maximumDiskBytes)
        memoryCache.countLimit = max(16, memoryCountLimit)
        memoryCache.totalCostLimit = max(4 * 1024 * 1024, memoryCostLimit)

        // Caching is opportunistic; a missing cache directory must never break the UI.
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        workQueue.async { [weak self] in
            self?.trimDiskCache()
        }
    }

    // MARK: Public API

    /// The scale of the main screen, with a 2x fallback for headless or unusual
    /// environments.
    static func mainScreenScale() -> CGFloat {
        NSScreen.main?.backingScaleFactor ?? 2
    }

    /// Rounded pixel dimensions for a point size at the given scale.
    static func pixelSize(for pointSize: NSSize, scale: CGFloat) -> CGSize {
        CGSize(
            width: max(1, ceil(pointSize.width * scale)),
            height: max(1, ceil(pointSize.height * scale))
        )
    }

    /// Stable cache key from content hash/id plus pixel size and renderer version.
    ///
    /// A small render fingerprint is included as well: the store can attach a page
    /// favicon or update the source color without changing the content hash, and the
    /// cached tile must not keep showing the older fallback.
    func cacheKey(for item: ClipboardItem, size: NSSize, scale: CGFloat) -> String {
        let token = Self.token(for: item)
        let pixels = Self.pixelSize(for: size, scale: max(1, scale))
        let fingerprint = Self.renderFingerprint(for: item)
        return "\(token)-\(fingerprint)-\(Int(pixels.width))x\(Int(pixels.height))-v\(Self.rendererVersion)"
    }

    /// Synchronous cache lookup. Checks memory first and then the disk cache.
    ///
    /// This method never renders. Use it in `configure(with:)` to avoid flashing a
    /// placeholder when a thumbnail is already available, and use the asynchronous
    /// `thumbnail(for:size:completion:)` for first-time generation.
    func cachedThumbnail(
        for item: ClipboardItem,
        size: NSSize,
        scale: CGFloat? = nil
    ) -> NSImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let actualScale = max(1, scale ?? Self.mainScreenScale())
        let key = cacheKey(for: item, size: size, scale: actualScale)
        let token = Self.token(for: item)
        let pixels = Self.pixelSize(for: size, scale: actualScale)

        if let image = memoryCache.object(forKey: key as NSString) {
            return image
        }
        guard let data = try? Data(contentsOf: fileURL(for: key)),
              let image = Self.image(fromEncodedData: data, pointSize: size) else {
            return nil
        }
        storeInMemory(image, key: key, token: token, pixels: pixels)
        return image
    }

    /// Generates or loads a thumbnail using the main screen scale.
    func thumbnail(
        for item: ClipboardItem,
        size: NSSize,
        completion: @escaping (NSImage?) -> Void
    ) {
        thumbnail(
            for: item,
            size: size,
            scale: Self.mainScreenScale(),
            completion: completion
        )
    }

    /// Generates or loads a thumbnail at an explicit scale.
    ///
    /// The completion runs on the main queue and is invoked exactly once per call.
    /// A missing or undecodable payload produces `nil`; it is not treated as an error.
    func thumbnail(
        for item: ClipboardItem,
        size: NSSize,
        scale: CGFloat,
        completion: @escaping (NSImage?) -> Void
    ) {
        guard size.width > 0, size.height > 0 else {
            deliver(nil, to: completion)
            return
        }

        let actualScale = max(1, scale)
        let key = cacheKey(for: item, size: size, scale: actualScale)
        let token = Self.token(for: item)
        let pixels = Self.pixelSize(for: size, scale: actualScale)

        if let image = memoryCache.object(forKey: key as NSString) {
            deliver(image, to: completion)
            return
        }

        stateLock.lock()
        if var callbacks = inFlight[key] {
            callbacks.append(completion)
            inFlight[key] = callbacks
            stateLock.unlock()
            return
        }
        inFlight[key] = [completion]
        stateLock.unlock()

        workQueue.async {
            var result: NSImage?

            if let data = try? Data(contentsOf: self.fileURL(for: key)),
               let image = Self.image(fromEncodedData: data, pointSize: size) {
                result = image
                self.storeInMemory(image, key: key, token: token, pixels: pixels)
            } else if let cgImage = self.renderCGImage(
                for: item,
                pixelSize: pixels
            ) {
                let image = NSImage(cgImage: cgImage, size: size)
                result = image
                self.storeInMemory(image, key: key, token: token, pixels: pixels)
                self.writeToDisk(cgImage, key: key)
            }

            self.finish(key: key, image: result)
        }
    }

    /// Asynchronously warms the memory/disk cache for a limited number of items.
    func prewarm(items: [ClipboardItem], size: NSSize, limit: Int = 24) {
        guard size.width > 0, size.height > 0, limit > 0 else { return }
        for item in items.prefix(limit) {
            thumbnail(for: item, size: size) { _ in }
        }
    }

    /// Removes every cached representation of a single item.
    func invalidate(item: ClipboardItem) {
        let token = Self.token(for: item)
        stateLock.lock()
        let registeredKeys = keyRegistry.removeValue(forKey: token) ?? []
        stateLock.unlock()

        for key in registeredKeys {
            memoryCache.removeObject(forKey: key as NSString)
            try? FileManager.default.removeItem(at: fileURL(for: key))
        }

        // Remove any disk entries that were written before the item was registered.
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for url in urls where url.lastPathComponent.hasPrefix("\(token)-") {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Drops all memory and disk entries. Pending completions receive `nil`.
    func invalidateAll() {
        memoryCache.removeAllObjects()

        stateLock.lock()
        let pending = inFlight.values.flatMap { $0 }
        inFlight.removeAll()
        keyRegistry.removeAll()
        stateLock.unlock()

        for completion in pending {
            deliver(nil, to: completion)
        }

        workQueue.async { [weak self] in
            guard let self else { return }
            let fileManager = FileManager.default
            if let urls = try? fileManager.contentsOfDirectory(
                at: self.directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for url in urls {
                    try? fileManager.removeItem(at: url)
                }
            }
        }
    }

    /// Alias for `invalidateAll()`.
    func clear() {
        invalidateAll()
    }

    /// Deletes the oldest disk cache entries until the cache fits in `maxBytes`.
    func trimDiskCache(maxBytes: Int? = nil) {
        let limit = max(0, maxBytes ?? maximumDiskBytes)
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var entries: [(url: URL, date: Date, size: Int)] = []
        var total = 0
        for url in urls where url.pathExtension.lowercased() == "png" {
            let values = try? url.resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey]
            )
            let size = values?.fileSize ?? 0
            total += size
            entries.append((
                url: url,
                date: values?.contentModificationDate ?? .distantPast,
                size: size
            ))
        }

        guard total > limit else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries {
            guard total > limit else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    // MARK: Cache internals

    private static func token(for item: ClipboardItem) -> String {
        let hash = item.contentHash.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash.isEmpty ? item.id.uuidString : hash
    }

    /// Cheap hash of every field that can change the rendered thumbnail without
    /// changing the item content hash.
    private static func renderFingerprint(for item: ClipboardItem) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ value: String) {
            for byte in value.utf8 {
                hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
            }
            hash = (hash ^ 0xFF) &* 0x0000_0100_0000_01B3
        }

        mix(item.kind.rawValue)
        switch item.kind {
        case .url:
            mix(item.urlString ?? "")
            mix(String(item.faviconData?.count ?? 0))
        case .image:
            mix(String(item.imagePNGData?.count ?? 0))
        case .file:
            mix(item.filePaths.first ?? "")
        case .color:
            mix(item.colorHex ?? "")
        case .text, .richText, .html:
            mix(item.sourceColorHex)
        }
        return String(hash, radix: 16)
    }

    private func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(key).appendingPathExtension("png")
    }

    private func storeInMemory(
        _ image: NSImage,
        key: String,
        token: String,
        pixels: CGSize
    ) {
        let cost = max(1, Int(pixels.width * pixels.height * 4))
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)

        stateLock.lock()
        var keys = keyRegistry[token] ?? []
        keys.insert(key)
        keyRegistry[token] = keys
        if keyRegistry.count > 4096 {
            // Bound memory used by the invalidation index. The NSCache itself stays
            // bounded by count/cost; invalidation still scans disk by prefix.
            keyRegistry.removeAll(keepingCapacity: true)
            keyRegistry[token] = keys
        }
        stateLock.unlock()
    }

    private func finish(key: String, image: NSImage?) {
        stateLock.lock()
        let callbacks = inFlight.removeValue(forKey: key) ?? []
        stateLock.unlock()
        for completion in callbacks {
            deliver(image, to: completion)
        }
    }

    private func deliver(_ image: NSImage?, to completion: @escaping (NSImage?) -> Void) {
        DispatchQueue.main.async {
            completion(image)
        }
    }

    private func writeToDisk(_ image: CGImage, key: String) {
        guard let data = Self.pngData(from: image) else { return }
        do {
            try data.write(to: fileURL(for: key), options: .atomic)
        } catch {
            // Disk caching is best-effort. The memory cache already holds the image.
            return
        }

        stateLock.lock()
        diskWriteCount += 1
        let shouldTrim = diskWriteCount % 32 == 0
        stateLock.unlock()
        if shouldTrim {
            trimDiskCache()
        }
    }

    // MARK: Rendering

    private func renderCGImage(
        for item: ClipboardItem,
        pixelSize: CGSize
    ) -> CGImage? {
        switch item.kind {
        case .image:
            if let data = item.imagePNGData,
               let source = Self.downscaledImage(
                   from: data,
                   maxPixel: max(pixelSize.width, pixelSize.height)
               ) {
                return Self.roundedImage(source, pixelSize: pixelSize, cornerRadiusRatio: 0.14)
            }
            return Self.typeTile(
                kind: item.kind,
                colorHex: item.sourceColorHex,
                pixelSize: pixelSize
            )

        case .url:
            if let favicon = item.faviconData,
               let source = Self.decodedImage(from: favicon) {
                return Self.iconTile(source, pixelSize: pixelSize)
            }
            return Self.monogramTile(
                text: Self.domainMonogram(for: item.urlString),
                seed: item.urlString ?? item.contentHash,
                pixelSize: pixelSize
            )

        case .file:
            if let path = item.filePaths.first,
               let icon = Self.fileIcon(path: path) {
                return Self.iconTile(icon, pixelSize: pixelSize)
            }
            if let fallback = Self.genericDocumentIcon() {
                return Self.iconTile(fallback, pixelSize: pixelSize)
            }
            return Self.typeTile(
                kind: item.kind,
                colorHex: item.sourceColorHex,
                pixelSize: pixelSize
            )

        case .color:
            return Self.colorSwatch(
                hex: item.colorHex ?? "#6C7BFF",
                pixelSize: pixelSize
            )

        case .text, .richText, .html:
            return Self.typeTile(
                kind: item.kind,
                colorHex: item.sourceColorHex,
                pixelSize: pixelSize
            )
        }
    }

    private static func image(fromEncodedData data: Data, pointSize: NSSize) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: pointSize)
    }

    private static func decodedImage(from data: Data) -> CGImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func downscaledImage(from data: Data, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return decodedImage(from: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(1, maxPixel.rounded(.up))),
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) {
            return thumbnail
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func fileIcon(path: String) -> CGImage? {
        let icon = NSWorkspace.shared.icon(forFile: path)
        return cgImage(from: icon)
    }

    private static func genericDocumentIcon() -> CGImage? {
        let icon = NSWorkspace.shared.icon(for: .data)
        return cgImage(from: icon)
    }

    private static func cgImage(from image: NSImage) -> CGImage? {
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static func makeContext(_ pixelSize: CGSize) -> CGContext? {
        let width = max(1, Int(pixelSize.width.rounded()))
        let height = max(1, Int(pixelSize.height.rounded()))
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func roundedImage(
        _ image: CGImage,
        pixelSize: CGSize,
        cornerRadiusRatio: CGFloat
    ) -> CGImage? {
        guard let context = makeContext(pixelSize) else { return nil }
        let rect = CGRect(origin: .zero, size: pixelSize)
        let radius = min(pixelSize.width, pixelSize.height) * cornerRadiusRatio

        context.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        ))
        context.clip()

        context.setFillColor(CGColor(gray: 0, alpha: 0.06))
        context.fill(rect)

        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let scale = min(pixelSize.width / imageWidth, pixelSize.height / imageHeight)
        let drawSize = CGSize(width: imageWidth * scale, height: imageHeight * scale)
        let drawRect = CGRect(
            x: (pixelSize.width - drawSize.width) / 2,
            y: (pixelSize.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        context.interpolationQuality = .high
        context.draw(image, in: drawRect)
        return context.makeImage()
    }

    private static func iconTile(_ image: CGImage, pixelSize: CGSize) -> CGImage? {
        guard let context = makeContext(pixelSize) else { return nil }
        let rect = CGRect(origin: .zero, size: pixelSize)
        let radius = min(pixelSize.width, pixelSize.height) * 0.18

        context.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        ))
        context.clip()
        context.setFillColor(CGColor(gray: 1, alpha: 0.92))
        context.fill(rect)

        let padding = min(pixelSize.width, pixelSize.height) * 0.16
        let target = rect.insetBy(dx: padding, dy: padding)
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let scale = min(target.width / imageWidth, target.height / imageHeight)
        let drawSize = CGSize(width: imageWidth * scale, height: imageHeight * scale)
        context.interpolationQuality = .high
        context.draw(
            image,
            in: CGRect(
                x: target.midX - drawSize.width / 2,
                y: target.midY - drawSize.height / 2,
                width: drawSize.width,
                height: drawSize.height
            )
        )
        return context.makeImage()
    }

    private static func monogramTile(
        text: String,
        seed: String,
        pixelSize: CGSize
    ) -> CGImage? {
        guard let context = makeContext(pixelSize) else { return nil }
        let rect = CGRect(origin: .zero, size: pixelSize)
        let radius = min(pixelSize.width, pixelSize.height) * 0.18

        context.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        ))
        context.clip()
        context.setFillColor(seedColor(seed))
        context.fill(rect)
        context.setFillColor(CGColor(gray: 0, alpha: 0.12))
        context.fill(rect)

        drawCenteredText(
            text,
            in: rect,
            context: context,
            fontSize: min(pixelSize.width, pixelSize.height) * 0.42,
            color: CGColor(gray: 1, alpha: 1)
        )
        return context.makeImage()
    }

    private static func typeTile(
        kind: ClipboardItemKind,
        colorHex: String,
        pixelSize: CGSize
    ) -> CGImage? {
        guard let context = makeContext(pixelSize) else { return nil }
        let rect = CGRect(origin: .zero, size: pixelSize)
        let radius = min(pixelSize.width, pixelSize.height) * 0.18

        context.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        ))
        context.clip()
        context.setFillColor(srgbColor(hex: colorHex, fallback: CGColor(gray: 0.45, alpha: 1)))
        context.fill(rect)
        context.setFillColor(CGColor(gray: 0, alpha: 0.16))
        context.fill(rect)

        drawCenteredText(
            monogram(for: kind),
            in: rect,
            context: context,
            fontSize: min(pixelSize.width, pixelSize.height) * 0.34,
            color: CGColor(gray: 1, alpha: 1)
        )
        return context.makeImage()
    }

    private static func colorSwatch(hex: String, pixelSize: CGSize) -> CGImage? {
        guard let context = makeContext(pixelSize) else { return nil }
        let rect = CGRect(origin: .zero, size: pixelSize)
        let radius = min(pixelSize.width, pixelSize.height) * 0.22

        context.addPath(CGPath(
            roundedRect: rect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        ))
        context.clip()
        context.setFillColor(srgbColor(hex: hex, fallback: CGColor(gray: 0.5, alpha: 1)))
        context.fill(rect)

        let lineWidth = max(1, min(pixelSize.width, pixelSize.height) * 0.025)
        let borderRect = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.18))
        context.setLineWidth(lineWidth)
        context.stroke(borderRect)
        return context.makeImage()
    }

    private static func drawCenteredText(
        _ text: String,
        in rect: CGRect,
        context: CGContext,
        fontSize: CGFloat,
        color: CGColor
    ) {
        guard !text.isEmpty else { return }
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        context.textPosition = CGPoint(
            x: rect.midX - bounds.width / 2 - bounds.minX,
            y: rect.midY - bounds.height / 2 - bounds.minY
        )
        CTLineDraw(line, context)
    }

    private static func monogram(for kind: ClipboardItemKind) -> String {
        switch kind {
        case .text: return "Aa"
        case .richText: return "RT"
        case .html: return "</>"
        case .url: return "URL"
        case .image: return "IMG"
        case .file: return "DOC"
        case .color: return "COL"
        }
    }

    private static func domainMonogram(for urlString: String?) -> String {
        guard let urlString,
              let url = URL(string: urlString),
              let host = url.host else {
            if let first = urlString?.first(where: { $0.isLetter || $0.isNumber }) {
                return String(first).uppercased()
            }
            return "URL"
        }
        let trimmed = host.lowercased().hasPrefix("www.")
            ? String(host.dropFirst(4))
            : host
        guard let first = trimmed.first(where: { $0.isLetter || $0.isNumber }) else {
            return "URL"
        }
        return String(first).uppercased()
    }

    private static func srgbColor(hex: String, fallback: CGColor) -> CGColor {
        guard let normalized = HexColor.normalized(hex) else { return fallback }
        let digits = normalized.dropFirst()
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            return fallback
        }
        return CGColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func seedColor(_ seed: String) -> CGColor {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        let hue = CGFloat(hash % 360) / 360
        return hsvColor(hue: hue, saturation: 0.52, value: 0.82)
    }

    private static func hsvColor(
        hue: CGFloat,
        saturation: CGFloat,
        value: CGFloat
    ) -> CGColor {
        let sector = hue * 6
        let index = Int(floor(sector)) % 6
        let fraction = sector - floor(sector)
        let p = value * (1 - saturation)
        let q = value * (1 - saturation * fraction)
        let t = value * (1 - saturation * (1 - fraction))

        let components: (CGFloat, CGFloat, CGFloat)
        switch index {
        case 0: components = (value, t, p)
        case 1: components = (q, value, p)
        case 2: components = (p, value, t)
        case 3: components = (p, q, value)
        case 4: components = (t, p, value)
        default: components = (value, p, q)
        }
        return CGColor(
            srgbRed: components.0,
            green: components.1,
            blue: components.2,
            alpha: 1
        )
    }

    private static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            pngType,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

// MARK: - Pasteboard representations

/// Builds pasteboard payloads that preserve every representation a clipboard item
/// carries. Used by bulk copy and drag & drop so both paths behave identically.
enum ClipboardPasteboardWriter {
    /// Converts a list of items into one or more pasteboard items. File items are
    /// expanded into one pasteboard item per path so Finder receives real file URLs.
    static func pasteboardItems(for items: [ClipboardItem]) -> [NSPasteboardItem] {
        items.flatMap { pasteboardItems(for: $0) }
    }

    /// Converts one item into pasteboard items. Multi-file entries expand per path.
    static func pasteboardItems(for item: ClipboardItem) -> [NSPasteboardItem] {
        if item.kind == .file, !item.filePaths.isEmpty {
            var results: [NSPasteboardItem] = []
            for path in item.filePaths {
                let pasteboardItem = NSPasteboardItem()
                _ = pasteboardItem.setString(
                    URL(fileURLWithPath: path).absoluteString,
                    forType: .fileURL
                )
                _ = pasteboardItem.setString(
                    (path as NSString).lastPathComponent,
                    forType: .string
                )
                results.append(pasteboardItem)
            }
            if !results.isEmpty {
                return results
            }
        }

        let pasteboardItem = NSPasteboardItem()
        fill(pasteboardItem, with: item)
        if pasteboardItem.types.isEmpty {
            _ = pasteboardItem.setString(fallbackText(for: item), forType: .string)
        }
        return [pasteboardItem]
    }

    /// Writes items to the pasteboard and returns the resulting change count.
    ///
    /// The pasteboard is never left empty: if writing structured representations
    /// fails, a plain-text newline-separated listing is written instead.
    @discardableResult
    static func write(
        _ items: [ClipboardItem],
        to pasteboard: NSPasteboard = .general
    ) -> Int {
        let pasteboardItems = pasteboardItems(for: items)
        pasteboard.clearContents()
        if !pasteboardItems.isEmpty,
           pasteboard.writeObjects(pasteboardItems as [NSPasteboardWriting]) {
            return pasteboard.changeCount
        }

        let fallback = items
            .map { fallbackText(for: $0) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        pasteboard.clearContents()
        if !fallback.isEmpty, pasteboard.setString(fallback, forType: .string) {
            return pasteboard.changeCount
        }

        // Last resort: guarantee a readable, non-empty pasteboard.
        pasteboard.clearContents()
        _ = pasteboard.setString(fallback.isEmpty ? " " : fallback, forType: .string)
        return pasteboard.changeCount
    }

    /// Plain-text representation used for fallbacks and drag previews.
    static func fallbackText(for item: ClipboardItem) -> String {
        switch item.kind {
        case .text, .richText, .html:
            if let text = item.text, !text.isEmpty {
                return text
            }
            let preview = item.previewText
            return preview.isEmpty ? item.displayTitle : preview
        case .url:
            return item.urlString ?? item.previewText
        case .color:
            return item.colorHex ?? item.previewText
        case .file:
            let paths = item.filePaths.joined(separator: "\n")
            return paths.isEmpty ? item.previewText : paths
        case .image:
            return item.previewText
        }
    }

    private static func fill(_ pasteboardItem: NSPasteboardItem, with item: ClipboardItem) {
        switch item.kind {
        case .text, .richText, .html:
            if let text = plainText(for: item), !text.isEmpty {
                _ = pasteboardItem.setString(text, forType: .string)
            }
            if let rtf = item.rtfData {
                _ = pasteboardItem.setData(rtf, forType: .rtf)
            }
            if let html = item.html, !html.isEmpty {
                _ = pasteboardItem.setString(html, forType: .html)
            }

        case .url:
            if let raw = item.urlString, !raw.isEmpty {
                _ = pasteboardItem.setString(raw, forType: .URL)
                _ = pasteboardItem.setString(raw, forType: .string)
                if let title = item.urlTitle, !title.isEmpty {
                    _ = pasteboardItem.setString(
                        title,
                        forType: NSPasteboard.PasteboardType("public.url-name")
                    )
                }
            }

        case .image:
            if let data = item.imagePNGData {
                _ = pasteboardItem.setData(data, forType: .png)
                if let representation = NSBitmapImageRep(data: data),
                   let tiff = representation.representation(using: .tiff, properties: [:]) {
                    _ = pasteboardItem.setData(tiff, forType: .tiff)
                }
            }

        case .color:
            let value = item.colorHex ?? item.text ?? ""
            if !value.isEmpty {
                _ = pasteboardItem.setString(value, forType: .string)
            }

        case .file:
            // Reached only when a file item has no paths; keep a readable fallback.
            let paths = item.filePaths.joined(separator: "\n")
            if !paths.isEmpty {
                _ = pasteboardItem.setString(paths, forType: .string)
            }
        }
    }

    /// Best-effort plain text, including RTF-only entries.
    private static func plainText(for item: ClipboardItem) -> String? {
        if let text = item.text, !text.isEmpty {
            return text
        }
        if let rtf = item.rtfData,
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil),
           !attributed.string.isEmpty {
            return attributed.string
        }
        if let html = item.html, !html.isEmpty {
            return item.previewText
        }
        return nil
    }
}

// MARK: - Multi-selection

/// Tracks multi-selection for clipboard items using Finder-style semantics:
/// plain click selects one item, Command-click toggles an item, and Shift-click
/// selects a contiguous range from the last anchor.
final class MultiSelectionCoordinator {
    private(set) var selectedIDs: Set<UUID> = []
    /// Anchor used for Shift-click ranges.
    private(set) var anchorID: UUID?
    /// Last item the user interacted with, used when the anchor was removed.
    private(set) var lastClickedID: UUID?

    var selectedCount: Int { selectedIDs.count }
    var isEmpty: Bool { selectedIDs.isEmpty }

    func isSelected(_ itemID: UUID) -> Bool {
        selectedIDs.contains(itemID)
    }

    /// Applies a click and returns the new selection.
    @discardableResult
    func handleClick(
        itemID: UUID,
        visibleIDs: [UUID],
        modifiers: NSEvent.ModifierFlags = []
    ) -> Set<UUID> {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.shift),
           let anchor = anchorID ?? lastClickedID,
           let anchorIndex = visibleIDs.firstIndex(of: anchor),
           let itemIndex = visibleIDs.firstIndex(of: itemID) {
            let bounds = anchorIndex <= itemIndex
                ? anchorIndex...itemIndex
                : itemIndex...anchorIndex
            let range = Set(visibleIDs[bounds])
            if flags.contains(.command) {
                selectedIDs.formUnion(range)
            } else {
                selectedIDs = range
            }
            lastClickedID = itemID
            if anchorID == nil {
                anchorID = itemID
            }
        } else if flags.contains(.command) {
            if selectedIDs.contains(itemID) {
                selectedIDs.remove(itemID)
                if anchorID == itemID {
                    anchorID = selectedIDs.contains(lastClickedID ?? itemID)
                        ? lastClickedID
                        : selectedIDs.first
                }
            } else {
                selectedIDs.insert(itemID)
                anchorID = itemID
            }
            lastClickedID = itemID
        } else {
            selectedIDs = [itemID]
            anchorID = itemID
            lastClickedID = itemID
        }

        if anchorID == nil {
            anchorID = itemID
        }
        return selectedIDs
    }

    /// Replaces the selection with every visible item.
    func selectAll(visibleIDs: [UUID]) {
        guard !visibleIDs.isEmpty else {
            clear()
            return
        }
        selectedIDs = Set(visibleIDs)
        if let first = visibleIDs.first {
            anchorID = first
        }
        lastClickedID = visibleIDs.last
    }

    /// Clears the selection and its anchors.
    func clear() {
        selectedIDs.removeAll()
        anchorID = nil
        lastClickedID = nil
    }

    /// Selects exactly one item. Useful for programmatic navigation.
    func selectOnly(_ itemID: UUID) {
        selectedIDs = [itemID]
        anchorID = itemID
        lastClickedID = itemID
    }

    /// Removes IDs that are no longer visible after a search or pinboard change.
    func prune(to visibleIDs: [UUID]) {
        let visible = Set(visibleIDs)
        selectedIDs.formIntersection(visible)
        if let anchorID, !visible.contains(anchorID) {
            self.anchorID = visibleIDs.first(where: { selectedIDs.contains($0) })
        }
        if let lastClickedID, !visible.contains(lastClickedID) {
            self.lastClickedID = visibleIDs.last(where: { selectedIDs.contains($0) })
        }
    }

    /// Selected items in the order they are displayed, not in set order.
    func selectedItems(from items: [ClipboardItem]) -> [ClipboardItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    // MARK: Bulk operations

    /// Copies every selected item as separate pasteboard items.
    ///
    /// When a store is supplied, the write is registered with
    /// `store.noteOwnWrite(changeCount:)` so history polling does not capture the
    /// app's own copy.
    @discardableResult
    func copySelected(
        from items: [ClipboardItem],
        to pasteboard: NSPasteboard = .general,
        store: ClipboardStore? = nil
    ) -> Bool {
        let chosen = selectedItems(from: items)
        guard !chosen.isEmpty else { return false }
        let changeCount = ClipboardPasteboardWriter.write(chosen, to: pasteboard)
        store?.noteOwnWrite(changeCount: changeCount)
        return true
    }

    /// Deletes every selected item through the store and clears the selection.
    @discardableResult
    func deleteSelected(from store: ClipboardStore) -> Int {
        let ids = selectedIDs
        guard !ids.isEmpty else { return 0 }
        for id in ids {
            store.deleteItem(id: id)
        }
        clear()
        return ids.count
    }

    /// Applies a closure to each selected item in display order.
    ///
    /// This keeps tagging and pinning integrations out of this file: the caller
    /// can pass any store or tag API it wants.
    @discardableResult
    func forEachSelected(
        in items: [ClipboardItem],
        _ body: (ClipboardItem) -> Void
    ) -> Int {
        let chosen = selectedItems(from: items)
        for item in chosen {
            body(item)
        }
        return chosen.count
    }

    /// Applies a caller-provided tag operation to each selected item.
    @discardableResult
    func applyTag(
        _ tag: String,
        in items: [ClipboardItem],
        using apply: (ClipboardItem, String) -> Void
    ) -> Int {
        forEachSelected(in: items) { apply($0, tag) }
    }

    /// Pins or unpins every selected item in a pinboard using the store API.
    @discardableResult
    func setPinned(
        _ pinned: Bool,
        pinboardID: UUID,
        in items: [ClipboardItem],
        store: ClipboardStore
    ) -> Int {
        forEachSelected(in: items) {
            store.setPinned(pinned, itemID: $0.id, pinboardID: pinboardID)
        }
    }
}

/// Compact bar shown above the drawer content while more than one item is selected.
final class BulkActionBarView: NSView {
    var onCopy: (() -> Void)?
    var onTag: (() -> Void)?
    var onDelete: (() -> Void)?

    private(set) var selectedCount = 0

    private let countLabel = NSTextField(labelWithString: "")
    private let copyButton = NSButton()
    private let tagButton = NSButton()
    private let deleteButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true

        countLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byTruncatingTail

        configureButton(
            copyButton,
            title: L10n.tr("Copy"),
            action: #selector(copyPressed),
            toolTip: L10n.tr("Copy selected items"),
            symbolName: "doc.on.doc"
        )
        configureButton(
            tagButton,
            title: L10n.tr("Tag"),
            action: #selector(tagPressed),
            toolTip: L10n.tr("Tag selected items"),
            symbolName: "tag"
        )
        configureButton(
            deleteButton,
            title: L10n.tr("Delete"),
            action: #selector(deletePressed),
            toolTip: L10n.tr("Delete selected items"),
            symbolName: "trash"
        )

        addSubview(countLabel)
        addSubview(copyButton)
        addSubview(tagButton)
        addSubview(deleteButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L10n.tr("Bulk actions"))
        setAccessibilityHelp(
            L10n.tr("Copy, tag or delete the selected clipboard items. Press Escape to clear the selection.")
        )
        updateButtonAccessibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    /// Updates the label and visibility. A count of zero hides the bar.
    func updateSelectionCount(_ count: Int) {
        selectedCount = max(0, count)
        countLabel.stringValue = count == 1
            ? L10n.tr("1 item selected")
            : L10n.format("%d items selected", selectedCount)
        countLabel.setAccessibilityLabel(countLabel.stringValue)
        isHidden = selectedCount == 0
        needsLayout = true
        needsDisplay = true
        superview?.needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 36)
    }

    override func layout() {
        super.layout()
        guard !isHidden else { return }

        let inset: CGFloat = 12
        let buttonHeight: CGFloat = 22
        let gap: CGFloat = 8
        let buttonWidths: [CGFloat] = [62, 54, 66]
        let buttons = [copyButton, tagButton, deleteButton]

        var x = bounds.width - inset
        for (index, button) in buttons.enumerated().reversed() {
            let width = buttonWidths[index]
            x -= width
            button.frame = NSRect(
                x: x,
                y: (bounds.height - buttonHeight) / 2,
                width: width,
                height: buttonHeight
            )
            x -= gap
        }

        countLabel.frame = NSRect(
            x: inset,
            y: (bounds.height - 16) / 2,
            width: max(0, x - inset),
            height: 16
        )
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        let dark = DrawerTheme.isDark(effectiveAppearance)
        layer?.cornerRadius = 10
        layer?.backgroundColor = (dark
            ? NSColor.white.withAlphaComponent(0.08)
            : NSColor.white.withAlphaComponent(0.62)).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = (dark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.08)).cgColor
    }

    // MARK: Actions

    @objc private func copyPressed() {
        onCopy?()
    }

    @objc private func tagPressed() {
        onTag?()
    }

    @objc private func deletePressed() {
        onDelete?()
    }

    // MARK: Helpers

    private func configureButton(
        _ button: NSButton,
        title: String,
        action: Selector,
        toolTip: String,
        symbolName: String
    ) {
        button.title = title
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11, weight: .medium)
        button.image = DrawerTheme.symbol(symbolName, size: 11, weight: .medium)
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.target = self
        button.action = action
        button.toolTip = toolTip
    }

    private func updateButtonAccessibility() {
        copyButton.setAccessibilityLabel(L10n.tr("Copy selected items"))
        copyButton.setAccessibilityHelp(
            "Copies every selected item to the clipboard, preserving text, links, images and files."
        )
        tagButton.setAccessibilityLabel(L10n.tr("Tag selected items"))
        tagButton.setAccessibilityHelp(L10n.tr("Applies a tag to every selected clipboard item."))
        deleteButton.setAccessibilityLabel(L10n.tr("Delete selected items"))
        deleteButton.setAccessibilityHelp(
            "Removes every selected item from clipboard history. This cannot be undone."
        )
    }
}

// MARK: - Drag and drop

/// A retained drag source. `NSDraggingSession` does not keep a strong reference to
/// its source, so `ClipboardDragHelper` attaches this object to the source view for
/// the lifetime of the drag.
final class ClipboardDragSource: NSObject, NSDraggingSource {
    let items: [ClipboardItem]
    private weak var view: NSView?

    init(items: [ClipboardItem], view: NSView) {
        self.items = items
        self.view = view
        super.init()
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        guard let view else { return }
        objc_setAssociatedObject(
            view,
            ClipboardDragHelper.associationKey,
            nil,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }
}

/// Builds drag payloads and starts dragging sessions for clipboard items.
enum ClipboardDragHelper {
    /// Internal marker type so Cippenheimer can recognize its own drags if needed.
    static let itemPasteboardType = NSPasteboard.PasteboardType(
        "io.github.cippenheimer.app.clipboard-item"
    )
    static let dragImageSize = NSSize(width: 72, height: 72)

    static let associationKey = UnsafeMutableRawPointer.allocate(
        byteCount: 1,
        alignment: 1
    )

    /// One source item can expand into several pasteboard items (multi-file entries).
    struct Entry {
        let item: ClipboardItem
        let pasteboardItem: NSPasteboardItem
    }

    /// Pasteboard items with an additional internal marker type.
    static func entries(for items: [ClipboardItem]) -> [Entry] {
        var result: [Entry] = []
        for item in items {
            for pasteboardItem in ClipboardPasteboardWriter.pasteboardItems(for: item) {
                _ = pasteboardItem.setString(
                    item.id.uuidString,
                    forType: itemPasteboardType
                )
                result.append(Entry(item: item, pasteboardItem: pasteboardItem))
            }
        }
        return result
    }

    /// Builds dragging items positioned around `origin` (in the source view's
    /// coordinate space). Frames are offset slightly to suggest a stack.
    static func makeDraggingItems(
        items: [ClipboardItem],
        origin: NSPoint,
        imageProvider: ((ClipboardItem, Int) -> NSImage?)? = nil
    ) -> [NSDraggingItem] {
        let entries = entries(for: items)
        let size = dragImageSize
        return entries.enumerated().map { index, entry in
            let draggingItem = NSDraggingItem(pasteboardWriter: entry.pasteboardItem)
            let offset = CGFloat(min(index, 6)) * 7
            let frame = NSRect(
                x: origin.x - size.width / 2 + offset,
                y: origin.y - size.height / 2 + offset,
                width: size.width,
                height: size.height
            )
            let image = imageProvider?(entry.item, index)
                ?? defaultDragImage(for: entry.item)
            draggingItem.setDraggingFrame(frame, contents: image)
            return draggingItem
        }
    }

    /// Starts a drag session from `view`.
    ///
    /// Call this from `mouseDragged(with:)` after the pointer has moved a few points
    /// from the mouse-down location. `items` should contain the whole selection when
    /// the dragged item is selected, or just the dragged item otherwise.
    @discardableResult
    static func beginDrag(
        items: [ClipboardItem],
        from view: NSView,
        event: NSEvent,
        imageProvider: ((ClipboardItem, Int) -> NSImage?)? = nil
    ) -> NSDraggingSession? {
        guard !items.isEmpty else { return nil }
        let origin = view.convert(event.locationInWindow, from: nil)
        let draggingItems = makeDraggingItems(
            items: items,
            origin: origin,
            imageProvider: imageProvider
        )
        guard !draggingItems.isEmpty else { return nil }

        let source = ClipboardDragSource(items: items, view: view)
        objc_setAssociatedObject(
            view,
            associationKey,
            source,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )

        let session = view.beginDraggingSession(
            with: draggingItems,
            event: event,
            source: source
        )
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .stack
        return session
    }

    /// Convenience for drags started from a single item.
    static func beginDrag(
        item: ClipboardItem,
        from view: NSView,
        event: NSEvent
    ) -> NSDraggingSession? {
        beginDrag(items: [item], from: view, event: event)
    }

    private static func defaultDragImage(for item: ClipboardItem) -> NSImage? {
        switch item.kind {
        case .image:
            if let data = item.imagePNGData, let image = NSImage(data: data) {
                return image
            }
        case .file:
            if let path = item.filePaths.first {
                return NSWorkspace.shared.icon(forFile: path)
            }
        case .url:
            if let data = item.faviconData, let image = NSImage(data: data) {
                return image
            }
        case .color:
            let color = HexColor.nsColor(item.colorHex ?? "#6C7BFF")
            return DrawerTheme.dotImage(color: color, diameter: 40)
        case .text, .richText, .html:
            break
        }
        return DrawerTheme.symbol(item.kind.symbolName, size: 30, weight: .medium)
    }
}

// MARK: - Accessibility

/// Fills in stable accessibility labels, roles and hints for the drawer hierarchy.
///
/// The drawer rebuilds cards, rows and pinboard tabs on every reload, so call
/// `configureDrawer(root:)` after each reload/layout pass. The function is
/// idempotent and never overwrites a non-empty label that was set explicitly.
enum AccessibilityConfigurator {
    /// Keyboard hint shared by cards and list rows.
    static let itemHelp = "Press Return to paste, Space to preview, Delete to remove. "
        + "Command-click to select multiple items. Drag to copy."

    /// Configures the whole drawer subtree.
    static func configureDrawer(root: NSView) {
        configure(root)
    }

    /// Configures a view and all of its descendants.
    static func configure(_ view: NSView) {
        apply(to: view)
        for subview in view.subviews {
            configure(subview)
        }
    }

    /// Applies item metadata to a card, row or any custom item view.
    static func configureItemView(
        _ view: NSView,
        label: String,
        help: String? = nil,
        role: NSAccessibility.Role = .button
    ) {
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(role)
        view.setAccessibilityLabel(label)
        view.setAccessibilityHelp(help ?? itemHelp)
        view.setAccessibilityChildren([])
        suppressTextElements(in: view)
    }

    /// Applies an explicit label and hint to a button without duplicating work.
    static func configureButton(
        _ button: NSButton,
        label: String?,
        help: String? = nil
    ) {
        if let label, !label.isEmpty {
            button.setAccessibilityLabel(label)
        }
        if let help, !help.isEmpty {
            button.setAccessibilityHelp(help)
        } else if let label, let derived = helpText(forButtonLabel: label) {
            button.setAccessibilityHelp(derived)
        }
    }

    /// Human-readable label for a clipboard item.
    static func itemLabel(for item: ClipboardItem) -> String {
        let title = truncated(
            item.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            limit: 140
        )
        var parts: [String] = []
        if !title.isEmpty {
            parts.append(title)
        }
        parts.append(item.kind.displayName)
        let source = truncated(
            item.sourceAppName.trimmingCharacters(in: .whitespacesAndNewlines),
            limit: 60
        )
        if !source.isEmpty {
            parts.append("from \(source)")
        }
        return parts.joined(separator: ", ")
    }

    /// Help text for an item view, optionally noting that it is selected.
    static func itemHelp(isSelected: Bool) -> String {
        (isSelected ? "Selected. " : "") + itemHelp
    }

    // MARK: Traversal

    private static func apply(to view: NSView) {
        if let searchField = view as? NSSearchField {
            searchField.setAccessibilityLabel("Search clipboard")
            searchField.setAccessibilityHelp(
                "Type to filter clipboard history. Press Escape to close the drawer."
            )
            return
        }

        if let card = view as? DrawerCardView {
            configureCard(card)
            return
        }

        if let row = view as? DrawerListRowView {
            configureRow(row)
            return
        }

        if let tab = view as? PinboardTabView {
            configureTab(tab)
            return
        }

        if let preview = view as? QuickPreviewView {
            configureQuickPreview(preview)
            return
        }

        if let bar = view as? BulkActionBarView {
            bar.setAccessibilityElement(true)
            bar.setAccessibilityRole(.toolbar)
            bar.setAccessibilityLabel(L10n.tr("Bulk actions"))
            return
        }

        if let button = view as? NSButton {
            configureGenericButton(button)
            return
        }

        if view is NSTextField {
            // Static labels keep their implicit static-text role. Avoid turning them
            // into separate elements inside cards and rows (handled by the callers).
            return
        }
    }

    private static func configureCard(_ card: DrawerCardView) {
        let label: String
        if let item = card.item {
            label = itemLabel(for: item)
            card.setAccessibilityHelp(itemHelp(isSelected: card.isSelectedCard))
        } else {
            label = visibleTexts(in: card).first ?? "Clipboard item"
            card.setAccessibilityHelp(itemHelp)
        }
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.button)
        card.setAccessibilityLabel(label)
        card.setAccessibilityChildren([])
        suppressTextElements(in: card)
    }

    private static func configureRow(_ row: DrawerListRowView) {
        let texts = visibleTexts(in: row)
        let label = texts.isEmpty
            ? (row.isSelectedRow ? "Selected clipboard item" : "Clipboard item")
            : texts.prefix(3).map { truncated($0, limit: 80) }.joined(separator: ", ")
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.button)
        row.setAccessibilityLabel(label)
        row.setAccessibilityHelp(itemHelp(isSelected: row.isSelectedRow))
        row.setAccessibilityChildren([])
        suppressTextElements(in: row)
    }

    private static func configureTab(_ tab: PinboardTabView) {
        let title = truncated(visibleTexts(in: tab).first ?? "Pinboard", limit: 60)
        let label = title.caseInsensitiveCompare("All") == .orderedSame
            ? "All items"
            : "\(title) pinboard"
        tab.setAccessibilityElement(true)
        tab.setAccessibilityRole(.button)
        tab.setAccessibilityLabel(label)
        tab.setAccessibilityValue(tab.isSelectedTab ? "selected" : nil)
        tab.setAccessibilityHelp(
            tab.isSelectedTab
                ? "Currently showing this pinboard."
                : "Shows only clipboard items pinned to this board."
        )
        tab.setAccessibilityChildren([])
        suppressTextElements(in: tab)
    }

    private static func configureQuickPreview(_ preview: QuickPreviewView) {
        let texts = visibleTexts(in: preview)
        preview.setAccessibilityElement(true)
        preview.setAccessibilityRole(.group)
        preview.setAccessibilityLabel(
            texts.isEmpty ? "Quick preview" : "Quick preview: \(texts[0])"
        )
        preview.setAccessibilityHelp(
            "Press Space or Escape to close the preview. Use the close button to dismiss."
        )
    }

    private static func configureGenericButton(_ button: NSButton) {
        button.setAccessibilityRole(.button)
        if isEmpty(button.accessibilityLabel()),
           let label = derivedLabel(for: button) {
            button.setAccessibilityLabel(label)
        }
        guard isEmpty(button.accessibilityHelp()) else { return }
        let label = button.accessibilityLabel() ?? derivedLabel(for: button)
        if let label, let help = helpText(forButtonLabel: label) {
            button.setAccessibilityHelp(help)
        }
    }

    private static func derivedLabel(for button: NSButton) -> String? {
        let title = button.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            return title
        }
        if let toolTip = button.toolTip?.trimmingCharacters(in: .whitespacesAndNewlines),
           !toolTip.isEmpty {
            return toolTip
        }
        if let description = button.image?.accessibilityDescription?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }
        return nil
    }

    private static func helpText(forButtonLabel label: String) -> String? {
        switch label {
        case "Create pinboard":
            return "Creates a new pinboard."
        case "Pinboard actions":
            return "Rename, recolor or delete the active pinboard, or clear clipboard history."
        case "Switch to list view":
            return "Shows clipboard items as a vertical list."
        case "Switch to grid view":
            return "Shows clipboard items as a horizontal grid."
        case "Close preview":
            return "Closes the quick preview."
        default:
            return nil
        }
    }

    private static func visibleTexts(in view: NSView) -> [String] {
        var texts: [String] = []
        func walk(_ current: NSView) {
            if let field = current as? NSTextField, !field.isHidden {
                let value = field.stringValue
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty, !texts.contains(value) {
                    texts.append(value)
                }
            }
            for subview in current.subviews {
                walk(subview)
            }
        }
        walk(view)
        return texts
    }

    private static func suppressTextElements(in view: NSView) {
        for subview in view.subviews {
            if subview is NSTextField {
                subview.setAccessibilityElement(false)
            }
            suppressTextElements(in: subview)
        }
    }

    private static func isEmpty(_ value: String?) -> Bool {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let clipped = String(text.prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clipped + "…"
    }
}

// MARK: - Integration contract
//
// The lead wires this file into the drawer as follows.
//
// 1. Thumbnails
//    - Keep one cache: `ThumbnailCache.shared` (or inject a custom instance).
//    - In `DrawerCardView.configure(with:index:isSelected:)` and
//      `DrawerListRowView.configure(with:index:isSelected:)`, first check
//      `cachedThumbnail(for:size:)` for an instant image. If it returns nil, call
//      `thumbnail(for:size:)` and update the image view from the main-queue
//      completion. Guard against stale completions by comparing `item.id` with the
//      view's current item ID.
//    - Card image preview is about 172x150 points; row thumbnail is 38x38 points.
//
// 2. Multi-selection
//    - Add `let selection = MultiSelectionCoordinator()` to `DrawerContentView`
//      (or `DrawerController`) and call `handleClick(itemID:visibleIDs:modifiers:)`
//      from card/row click handlers. The existing `onClick` closure only receives
//      `(index, clickCount)`; either extend it with `NSEvent.ModifierFlags` or read
//      `NSApp.currentEvent?.modifierFlags ?? []` inside the handler.
//    - Call `selection.prune(to: items.map(\.id))` after every reload so hidden
//      items are not part of a bulk action.
//    - Reflect the selection by calling `setSelected(_:)` on cards and rows based
//      on `selection.isSelected(item.id)`.
//    - Insert a `BulkActionBarView` near the top row (for example below the search
//      field) and call `updateSelectionCount(selection.selectedCount)`. Wire
//      `onCopy` to `selection.copySelected(from: items, store: store)`, `onTag` to
//      your tag UI, and `onDelete` to `selection.deleteSelected(from: store)`.
//    - Bulk copy already calls `store.noteOwnWrite(changeCount:)`, preventing the
//      poller from re-capturing the app's own pasteboard write.
//
// 3. Drag and drop
//    - Add these stored properties to `DrawerCardView` and `DrawerListRowView`:
//      `private var mouseDownPoint: NSPoint?`
//      and a closure `var itemsForDrag: (() -> [ClipboardItem])?`.
//    - In `mouseDown(with:)`, save `convert(event.locationInWindow, from: nil)` and
//      keep the existing click handling. In `mouseDragged(with:)`:
//
//          guard let start = mouseDownPoint else { return }
//          let point = convert(event.locationInWindow, from: nil)
//          guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
//          guard let items = itemsForDrag?(), !items.isEmpty else { return }
//          mouseDownPoint = nil
//          ClipboardDragHelper.beginDrag(items: items, from: self, event: event)
//
//    - `DrawerContentView` supplies `itemsForDrag`: when the dragged index is part
//      of the current multi-selection, return `selection.selectedItems(from: items)`;
//      otherwise return `[items[index]]`.
//    - Do not start a drag on double-click; let the existing activate/paste path run.
//
// 4. Accessibility
//    - Call `AccessibilityConfigurator.configureDrawer(root: contentView)` at the
//      end of `DrawerContentView.reload(...)` and after `layoutSubtreeIfNeeded()`
//      in `DrawerController.show()`. The pass is idempotent and cheap enough for
//      reloads, but it must run after cards, rows, tabs and the bulk bar exist.
//    - Use `AccessibilityConfigurator.configureItemView(_:label:help:)` for any new
//      custom item view, and `configureButton(_:label:help:)` for icon-only buttons.
//
// 5. Privacy
//    - Nothing in this file performs network requests, prompts for permissions or
//      uses Accessibility/Input Monitoring APIs. Drags use only public AppKit APIs.
