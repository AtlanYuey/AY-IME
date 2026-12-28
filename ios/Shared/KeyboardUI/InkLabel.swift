import CoreText
import UIKit

/// A label that centres punctuation by what is visible of it. Chinese marks are as wide as a
/// character with the ink in one corner or half (，。【》？), so on a key they looked pushed aside.
final class InkLabel: UILabel {
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.offsetBy(dx: Self.shift(text, font), dy: 0))
    }

    private static var shifts: [String: CGFloat] = [:]

    private static func shift(_ text: String?, _ font: UIFont?) -> CGFloat {
        guard let text, let font, !text.isEmpty, text.count <= 2,
              text.unicodeScalars.allSatisfy({ !$0.properties.isAlphabetic && $0.properties.numericType == nil }) else { return 0 }
        let key = "\(font.fontName) \(font.pointSize) \(text)"
        if let known = shifts[key] { return known }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let shift = ink.isNull || ink.isInfinite || ink.width <= 0 ? 0 : width / 2 - ink.midX
        if shifts.count > 400 { shifts.removeAll() }
        shifts[key] = shift
        return shift
    }
}
