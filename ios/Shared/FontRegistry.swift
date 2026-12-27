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
        let ext = source.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw NSError(domain: "AYIME", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持这种字体格式"])
        }
        if let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 64 * 1024 * 1024 {
            throw NSError(domain: "AYIME", code: 2, userInfo: [NSLocalizedDescriptionKey: "字体文件过大（上限 64 MB）"])
        }
        let families = families(in: source)
        guard !families.isEmpty else {
            throw NSError(domain: "AYIME", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法识别这个字体文件"])
        }
        try FileManager.default.createDirectory(at: AppGroup.fontsDir, withIntermediateDirectories: true)
        let safeName = source.lastPathComponent
        let target = AppGroup.fontsDir.appendingPathComponent(safeName)
        if FileManager.default.fileExists(atPath: target.path) {
            var error: Unmanaged<CFError>?
            CTFontManagerUnregisterFontsForURL(target as CFURL, .process, &error)
            lock.lock(); registered.remove(safeName); lock.unlock()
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
        // UIFont silently falls back when the family is missing; verify against exact,
        // case-insensitive, or localized imported-font family names.
        if font.familyName.caseInsensitiveCompare(family) == .orderedSame { return font }
        for candidateFamily in UIFont.familyNames where candidateFamily.caseInsensitiveCompare(family) == .orderedSame {
            let d = UIFontDescriptor(fontAttributes: [
                .family: candidateFamily,
                .traits: [UIFontDescriptor.TraitKey.weight: w.rawValue],
            ])
            return UIFont(descriptor: d, size: size)
        }
        // Check CoreText descriptors from imported files (handles localized CJK family names).
        if let files = try? FileManager.default.contentsOfDirectory(at: AppGroup.fontsDir, includingPropertiesForKeys: nil) {
            for url in files where supportedExtensions.contains(url.pathExtension.lowercased()) {
                guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { continue }
                for d in descs {
                    let fam = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String
                    let disp = CTFontDescriptorCopyAttribute(d, kCTFontDisplayNameAttribute) as? String
                    if fam?.caseInsensitiveCompare(family) == .orderedSame || disp?.caseInsensitiveCompare(family) == .orderedSame,
                       let psName = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String,
                       let resolved = UIFont(name: psName, size: size) {
                        let weighted = resolved.fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: w.rawValue]])
                        return UIFont(descriptor: weighted, size: size)
                    }
                }
            }
        }
        return .systemFont(ofSize: size, weight: w)
    }
}
