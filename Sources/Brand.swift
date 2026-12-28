import AppKit

enum Brand {
    /// 32 pt master. The first downstroke ends in a speech-bubble tail.
    static func mark() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: .init(x:2,y:26))
        p.line(to:.init(x:2,y:13))
        p.curve(to:.init(x:10.5,y:4.5), controlPoint1:.init(x:2,y:8),controlPoint2:.init(x:5.5,y:4.5))
        p.curve(to:.init(x:16,y:6.5),controlPoint1:.init(x:12.7,y:4.5),controlPoint2:.init(x:14.5,y:5.2))
        p.curve(to:.init(x:21.5,y:4.5),controlPoint1:.init(x:17.5,y:5.2),controlPoint2:.init(x:19.3,y:4.5))
        p.curve(to:.init(x:30,y:13),controlPoint1:.init(x:26.5,y:4.5),controlPoint2:.init(x:30,y:8))
        p.line(to:.init(x:30,y:17))
        p.curve(to:.init(x:24,y:23),controlPoint1:.init(x:30,y:20.3),controlPoint2:.init(x:27.3,y:23))
        p.line(to:.init(x:24,y:13))
        p.curve(to:.init(x:19,y:13),controlPoint1:.init(x:24,y:9.6),controlPoint2:.init(x:19,y:9.6))
        p.line(to:.init(x:19,y:20))
        p.curve(to:.init(x:13,y:20),controlPoint1:.init(x:19,y:24),controlPoint2:.init(x:13,y:24))
        p.line(to:.init(x:13,y:13))
        p.curve(to:.init(x:8,y:13),controlPoint1:.init(x:13,y:9.6),controlPoint2:.init(x:8,y:9.6))
        p.line(to:.init(x:8,y:21))
        p.curve(to:.init(x:2,y:27.5),controlPoint1:.init(x:8,y:24.6),controlPoint2:.init(x:5.7,y:27.5))
        p.close()
        return p
    }
    static func draw(in rect:NSRect, color:NSColor) {
        let path = mark()
        var t = AffineTransform()
        t.translate(x:rect.minX,y:rect.maxY)
        t.scale(x:rect.width/32,y: -rect.height/32)
        path.transform(using:t)
        color.setFill(); path.fill()
    }
    static func icon(_ rect:NSRect) {
        let side = rect.width
        let box = NSBezierPath(roundedRect:rect,xRadius:side * 0.235,yRadius:side * 0.235)
        NSColor(srgbRed:0.077,green:0.083,blue:0.115,alpha:1).setFill(); box.fill()
        NSColor(white:0.9,alpha:0.14).setStroke()
        box.lineWidth = side / 160; box.stroke()
        draw(in:rect.insetBy(dx:0.131*side,dy:0.131*side),
             color:NSColor(srgbRed:0.832,green:0.877,blue:0.995,alpha:1))
    }
    static func tile(_ side: CGFloat) -> NSImage {
        NSImage(size:.init(width:side,height:side),flipped:false) { rect in
            icon(rect.insetBy(dx:0.5,dy:0.5)); return true
        }
    }
    static func template() -> NSImage {
        let i = NSImage(size:NSSize(width:21,height:21),flipped:false) { rect in
            draw(in:rect,color:.black); return true
        }
        i.isTemplate = true
        return i
    }
    static func live(_ level: Float, phase: Double) -> NSImage {
        NSImage(size:NSSize(width:21,height:18),flipped:false) { _ in
            NSColor.systemRed.setFill()
            for n in 0..<4 {
                let v = 0.48 + 0.52 * abs(sin(phase*6 + Double(n)*1.6))
                let h = 4 + 13 * CGFloat(level) * v
                NSBezierPath(roundedRect:NSRect(x:CGFloat(n)*5+1,y:9-h/2,width:3.3,height:h),
                             xRadius:1.6,yRadius:1.6).fill()
            }
            return true
        }
    }
}
