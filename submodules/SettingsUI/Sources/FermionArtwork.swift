import UIKit

/// A compact version of the app's folded F, drawn at the target scale for Settings.
public enum FermionArtwork {
    public static let settingsIcon = icon(size: 30)

    static func icon(size: CGFloat, colors: (Int, Int, Int) = (0x336493, 0x101C43, 0x9DEBFF)) -> UIImage {
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { output in
            let c = output.cgContext
            c.scaleBy(x: size / 100, y: size / 100)
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerRadius: 24).addClip()
            gradient(c, colors.0, colors.1, from: .zero, to: CGPoint(x: 85, y: 90))
            color(colors.2).setStroke()
            c.setLineWidth(3.2)
            c.addArc(center: CGPoint(x: 73, y: 26), radius: 16, startAngle: 0, endAngle: 1.5 * .pi, clockwise: false)
            c.strokePath()
            color(colors.2).setFill()
            c.fillEllipse(in: CGRect(x: 79, y: 9, width: 11, height: 11))
            let plane = UIBezierPath()
            plane.move(to: CGPoint(x: 16, y: 49))
            plane.addLine(to: CGPoint(x: 71, y: 27))
            plane.addQuadCurve(to: CGPoint(x: 76, y: 31), controlPoint: CGPoint(x: 78, y: 24))
            plane.addLine(to: CGPoint(x: 65, y: 77))
            plane.addQuadCurve(to: CGPoint(x: 60, y: 79), controlPoint: CGPoint(x: 64, y: 82))
            plane.addLine(to: CGPoint(x: 43, y: 66))
            plane.addLine(to: CGPoint(x: 34, y: 79))
            plane.addLine(to: CGPoint(x: 30, y: 59))
            plane.addLine(to: CGPoint(x: 16, y: 54))
            plane.addQuadCurve(to: CGPoint(x: 16, y: 49), controlPoint: CGPoint(x: 10, y: 52))
            UIColor.white.setFill()
            plane.fill()
            polygon(c, 0x86C9EF, [(30, 59), (65, 38), (34, 79)])
            polygon(c, 0x19345E, [(34, 79), (40, 45), (65, 38), (59, 45), (46, 49), (45, 55), (57, 52), (55, 59), (44, 62), (38, 77)])
        }
    }

    private static func polygon(_ c: CGContext, _ hex: Int, _ points: [(CGFloat, CGFloat)]) {
        c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        c.setFillColor(color(hex).cgColor)
        c.fillPath()
    }

    static func color(_ rgb: Int) -> UIColor {
        return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func gradient(_ c: CGContext, _ start: Int, _ end: Int, from: CGPoint, to: CGPoint) {
        let stops = [color(start).cgColor, color(end).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops, locations: nil) {
            c.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }
}
