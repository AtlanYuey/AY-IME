import UIKit

/// The ground under a keyboard that is dark in a light system, or the other way round: what iOS draws
/// there has the system's colour, and so has the strip with the globe below, which no keyboard can change.
final class KeyboardGround: UIView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    private var shape: CAShapeLayer { layer as! CAShapeLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(style: KeyboardStyle) {
        isHidden = !style.needsOwnGround
        shape.fillColor = style.previewBackground.cgColor
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shape.path = Self.path(in: bounds, isPad: traitCollection.userInterfaceIdiom == .pad)
    }

    /// Since iOS 26 the keyboard of an iPhone has round corners at the top, measured 27 points. On an
    /// iPad the system's own bar lies above ours.
    static func path(in rect: CGRect, isPad: Bool, modern: Bool = KeyboardStyle.isModernDesign) -> CGPath {
        guard modern else { return CGPath(rect: rect, transform: nil) }
        let limit = min(rect.width, rect.height) / 2
        let top = min(limit, isPad ? 12 : 27), bottom = min(limit, 12)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: top)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.midY), radius: top)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.midX, y: rect.maxY), radius: bottom)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.midY), radius: bottom)
        path.closeSubpath()
        return path
    }
}
