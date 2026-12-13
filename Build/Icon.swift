import AppKit
for base in [16,32,128,256,512] {
    for scale in [1,2] {
        let size = base * scale
        let map = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:size, pixelsHigh:size, bitsPerSample:8, samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let context = NSGraphicsContext(bitmapImageRep:map)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let ratio = CGFloat(size)/1024
        context.cgContext.scaleBy(x:ratio,y:ratio)
        let box = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:188,yRadius:188)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 21 * ratio
        shadow.shadowOffset = NSSize(width:0,height:-11 * ratio)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.set()
        NSColor(calibratedRed:0.03,green:0.21,blue:0.17,alpha:1).setFill()
        box.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting:NSColor(calibratedRed:0.095,green:0.52,blue:0.425,alpha:1),ending:NSColor(calibratedRed:0.015,green:0.25,blue:0.21,alpha:1))!.draw(in:box, angle:-80)
        for x: CGFloat in [262,536] {
            let mark = NSBezierPath()
            mark.move(to:NSPoint(x:x+103,y:300))
            mark.curve(to:NSPoint(x:x+221,y:552),controlPoint1:NSPoint(x:x+195,y:363),controlPoint2:NSPoint(x:x+221,y:451))
            mark.line(to:NSPoint(x:x+221,y:644))
            mark.curve(to:NSPoint(x:x+155,y:710),controlPoint1:NSPoint(x:x+221,y:687),controlPoint2:NSPoint(x:x+198,y:710))
            mark.line(to:NSPoint(x:x+67,y:710))
            mark.curve(to:NSPoint(x:x,y:644),controlPoint1:NSPoint(x:x+23,y:710),controlPoint2:NSPoint(x:x,y:686))
            mark.line(to:NSPoint(x:x,y:558))
            mark.curve(to:NSPoint(x:x+67,y:491),controlPoint1:NSPoint(x:x,y:515),controlPoint2:NSPoint(x:x+23,y:491))
            mark.line(to:NSPoint(x:x+110,y:491))
            mark.curve(to:NSPoint(x:x+45,y:366),controlPoint1:NSPoint(x:x+110,y:451),controlPoint2:NSPoint(x:x+84,y:405))
            mark.curve(to:NSPoint(x:x+103,y:300),controlPoint1:NSPoint(x:x+6,y:327),controlPoint2:NSPoint(x:x+56,y:268))
            mark.close()
            (x < 300 ? NSColor.white : NSColor(calibratedRed:0.74,green:0.96,blue:0.77,alpha:1)).setFill()
            mark.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let file = ".build/Shiju.iconset/icon_\(base)x\(base)"+(scale==2 ? "@2x":"")+".png"
        try map.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
    }
}
