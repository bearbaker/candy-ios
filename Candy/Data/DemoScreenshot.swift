import UIKit

/// The picture demo mode shows for "screenshot" requests: a small login screen,
/// drawn on the phone so the demo needs no bundled image or network.
enum DemoScreenshot {
    static let png: Data = {
        let size = CGSize(width: 390, height: 844)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor(red: 0.98, green: 0.97, blue: 0.96, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // Status bar + logo tile
            let lemon = UIColor(red: 1, green: 0.78, blue: 0.24, alpha: 1)
            lemon.setFill()
            UIBezierPath(roundedRect: CGRect(x: 163, y: 150, width: 64, height: 64), cornerRadius: 20).fill()

            let plum = UIColor(red: 0.11, green: 0.09, blue: 0.14, alpha: 1)
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30, weight: .heavy), .foregroundColor: plum]
            draw("Sweet Shop", at: 240, attrs: title, width: size.width)
            let sub: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.gray]
            draw("Welcome back! Sign in to continue.", at: 284, attrs: sub, width: size.width)

            // Fields
            for (i, label) in ["you@example.com", "••••••••"].enumerated() {
                let rect = CGRect(x: 32, y: 350 + CGFloat(i) * 72, width: 326, height: 54)
                UIColor.white.setFill()
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 14)
                path.fill()
                UIColor(white: 0.85, alpha: 1).setStroke()
                path.lineWidth = 1.5
                path.stroke()
                (label as NSString).draw(at: CGPoint(x: rect.minX + 16, y: rect.minY + 16),
                                         withAttributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.darkGray])
            }

            // Button with a spinner
            let raspberry = UIColor(red: 0.76, green: 0.09, blue: 0.36, alpha: 1)
            raspberry.setFill()
            UIBezierPath(roundedRect: CGRect(x: 32, y: 510, width: 326, height: 56), cornerRadius: 28).fill()
            let arc = UIBezierPath(arcCenter: CGPoint(x: 195, y: 538), radius: 11, startAngle: 0, endAngle: .pi * 1.5, clockwise: true)
            UIColor.white.setStroke()
            arc.lineWidth = 3
            arc.lineCapStyle = .round
            arc.stroke()

            let hint: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: raspberry]
            draw("Hmm, that password didn't work. Try again?", at: 600, attrs: hint, width: size.width)
        }
        return image.pngData() ?? Data()
    }()

    private static func draw(_ text: String, at y: CGFloat, attrs: [NSAttributedString.Key: Any], width: CGFloat) {
        let s = text as NSString
        let w = s.size(withAttributes: attrs).width
        s.draw(at: CGPoint(x: (width - w) / 2, y: y), withAttributes: attrs)
    }
}
