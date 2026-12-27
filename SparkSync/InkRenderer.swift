import UIKit

enum InkRenderer {
    static func draw(_ strokes: [[InkPoint]], layout: PageLayout, scale: CGFloat, in context: CGContext) {
        func at(_ p: InkPoint) -> CGPoint {
            let q = layout.position(p)
            return CGPoint(x: CGFloat(q.x) * scale, y: CGFloat(q.y) * scale)
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(UIColor.black.cgColor)
        for stroke in strokes {
            guard let first = stroke.first else { continue }
            var from = at(first)
            if stroke.count == 1 {
                context.setLineWidth(CGFloat(PageLayout.lineWidth(first.pressure)) * scale)
                context.move(to: from)
                context.addLine(to: from)
                context.strokePath()
            }
            for p in stroke.dropFirst() {
                let to = at(p)
                context.setLineWidth(CGFloat(PageLayout.lineWidth(p.pressure)) * scale)
                context.move(to: from)
                context.addLine(to: to)
                context.strokePath()
                from = to
            }
        }
    }

    static func pdf(_ strokes: [[InkPoint]], layout: PageLayout) -> Data {
        let scale = CGFloat(PageLayout.pointsPerUnit)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(layout.size.width) * scale, height: CGFloat(layout.size.height) * scale)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { pdf in
            pdf.beginPage()
            draw(strokes, layout: layout, scale: scale, in: pdf.cgContext)
        }
    }

    /// White page, `width` pixels wide.
    static func image(_ strokes: [[InkPoint]], layout: PageLayout, width: CGFloat) -> UIImage {
        let scale = width / CGFloat(layout.size.width)
        let size = CGSize(width: width, height: CGFloat(layout.size.height) * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { r in
            UIColor.white.setFill()
            r.fill(CGRect(origin: .zero, size: size))
            draw(strokes, layout: layout, scale: scale, in: r.cgContext)
        }
    }
}
