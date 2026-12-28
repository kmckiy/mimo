import AppKit

@main
struct Render {
    static func bitmap(_ w:Int, _ h:Int, at path:String, draw: ()->Void) throws {
        let image = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:image)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.shouldAntialias = true
        draw()
        NSGraphicsContext.restoreGraphicsState()
        try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path))
    }
    static func main() throws {
        let out = CommandLine.arguments[1]
        try FileManager.default.createDirectory(atPath:out,withIntermediateDirectories:true)
        for size in [16,32,128,256,512] {
            for factor in [1,2] {
                let px = size * factor
                let pad = (Double(px)*0.10).rounded()
                try bitmap(px,px,at:out+"/icon_\(size)x\(size)\(factor > 1 ? "@2x" : "").png") {
                    Brand.icon(NSRect(x:pad,y:pad,width: Double(px) - 2*pad,height:Double(px) - 2*pad))
                }
            }
        }
        if CommandLine.arguments.count > 2 {
            let folder = CommandLine.arguments[2]
            try bitmap(640,640,at:folder+"/mimo.png") {
                Brand.icon(NSRect(x:24,y:24,width:592,height:592))
            }
            try bitmap(1184,364,at:folder+"/lockup.png") {
                let bg = NSColor(srgbRed:0.077,green:0.083,blue:0.115,alpha:1)
                let fg = NSColor(srgbRed:0.832,green:0.877,blue:0.995,alpha:1)
                bg.setFill(); NSBezierPath(roundedRect:NSRect(x:0,y:0,width:1184,height:364),xRadius:48,yRadius:48).fill()
                Brand.draw(in:NSRect(x:106,y:67,width:230,height:230),color:fg)
                let font = NSFont.systemFont(ofSize:156,weight:.semibold)
                let rounded = NSFont(descriptor:font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor,size:156) ?? font
                ("mimo" as NSString).draw(at:NSPoint(x:365,y:99),withAttributes:[.font:rounded,.kern:-6,.foregroundColor:fg])
                let style: [NSAttributedString.Key:Any] = [.font:NSFont.monospacedSystemFont(ofSize:25,weight:.medium),.foregroundColor:fg.withAlphaComponent(0.78)]
                ("OFFLINE" as NSString).draw(at:NSPoint(x:949,y:187),withAttributes:style)
                ("macOS" as NSString).draw(at:NSPoint(x:949,y:144),withAttributes:style)
                fg.withAlphaComponent(0.26).setFill()
                NSRect(x:892,y:132,width:2,height:100).fill()
            }
            try bitmap(152,36,at:folder+"/sizes.png") {
                for n in 0...1 {
                    (n == 0 ? NSColor.white : .black).setFill()
                    NSRect(x:n*76,y:0,width:76,height:36).fill()
                    for side in [16,32] {
                        Brand.draw(in:NSRect(x:n*76+(side == 16 ? 8:36),y:(36-side)/2,width:side,height:side),color:n==0 ? .black:.white)
                    }
                }
            }
        }
    }
}
