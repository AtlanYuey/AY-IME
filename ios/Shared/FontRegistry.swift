import CoreText
import UIKit

/// Fonts imported by the user live in the App Group so the keyboard can use them.
enum FontRegistry {
    struct ImportedFont: Identifiable, Hashable, Sendable {
        var id: String { fileName }
        let fileName: String
        let families: [String]
    }

    nonisolated(unsafe) private static var registered = Set<String>()
    private static let lock = NSLock()

    static let supportedExtensions = ["ttf", "otf", "ttc", "otc"]

    /// Registers every imported font for this process. Cheap to call repeatedly.
    static func registerAll() {
        lock.lock(); defer { lock.unlock() }
        guard let files = try? FileManager.default.contentsOfDirectory(at: AppGroup.fontsDir, includingPropertiesForKeys: nil) else { return }
        for url in files where supportedExtensions.contains(url.pathExtension.lowercased()) {
            guard !registered.contains(url.lastPathComponent) else { continue }
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                registered.insert(url.lastPathComponent)
            }
        }
    }

    static func families(in url: URL) -> [String] {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return [] }
        var names: [String] = []
        for d in descriptors {
            if let family = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String, !names.contains(family) {
                names.append(family)
            }
        }
        return names
    }

    static func importedFonts() -> [ImportedFont] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: AppGroup.fontsDir, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ImportedFont(fileName: $0.lastPathComponent, families: families(in: $0)) }
    }

    /// Copies a font file into the shared container. Returns its family names.
    static func importFont(from source: URL) throws -> [String] {
        let families = families(in: source)
        guard !families.isEmpty else {
            throw NSError(domain: "AYIME", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法识别这个字体文件"])
        }
        try FileManager.default.createDirectory(at: AppGroup.fontsDir, withIntermediateDirectories: true)
        let target = AppGroup.fontsDir.appendingPathComponent(source.lastPathComponent)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        try FileManager.default.copyItem(at: source, to: target)
        registerAll()
        return families
    }

    static func remove(_ font: ImportedFont) {
        let url = AppGroup.fontsDir.appendingPathComponent(font.fileName)
        var error: Unmanaged<CFError>?
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, &error)
        lock.lock(); registered.remove(font.fileName); lock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    /// Resolves a font by family name and CSS-style weight, falling back to the system font.
    static func font(family: String, size: CGFloat, weight: Int) -> UIFont {
        let w = UIFont.Weight(cssWeight: weight)
        guard family != "system", !family.isEmpty else {
            return .systemFont(ofSize: size, weight: w)
        }
        registerAll()
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [UIFontDescriptor.TraitKey.weight: w.rawValue],
        ])
        let font = UIFont(descriptor: descriptor, size: size)
        // UIFont silently falls back when the family is missing; detect that.
        if font.familyName == family { return font }
        return .systemFont(ofSize: size, weight: w)
    }
}
