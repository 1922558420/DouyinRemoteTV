import AppKit
let base = URL(fileURLWithPath:"TV/Assets.xcassets/AppIcon.brandassets")
let cyan=NSColor(srgbRed:0.05,green:0.92,blue:0.87,alpha:1)
let rose=NSColor(srgbRed:1,green:0.13,blue:0.32,alpha:1)
for case let url as URL in FileManager.default.enumerator(at:base,includingPropertiesForKeys:nil)! where url.pathExtension=="imageset" {
    let path=url.path
    let shelf=path.contains("Top Shelf")
    let w0=shelf ? (path.contains("Wide") ? 2320 : 1920) : (path.contains("Store") ? 1280 : 400)
    let h0=shelf ? 720 : w0*3/5
    let name=shelf ? (w0==2320 ? "wide":"top") : (path.contains("Back.") ? "back":(path.contains("Middle.") ? "middle":"front"))
    for scale in 1...2 {
        let w=w0*scale,h=h0*scale
        let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.clear(CGRect(x:0,y:0,width:w,height:h))
        if shelf || name=="back" {
            NSGradient(starting:NSColor(srgbRed:0.035,green:0.12,blue:0.17,alpha:1),ending:NSColor(srgbRed:0.09,green:0.023,blue:0.095,alpha:1))!.draw(in:CGRect(x:0,y:0,width:w,height:h),angle:-30)
        }
        ctx.translateBy(x:CGFloat(w)/2,y:CGFloat(h)/2)
        let unit=CGFloat(h)/(shelf ? 390:240)
        ctx.scaleBy(x:unit,y:unit)
        func arrow(_ x:CGFloat,_ y:CGFloat,_ color:NSColor){
            ctx.saveGState();ctx.translateBy(x:x,y:y)
            ctx.move(to:CGPoint(x:-43,y:54));ctx.addLine(to:CGPoint(x:48,y:0));ctx.addLine(to:CGPoint(x:-43,y:-54));ctx.closePath()
            ctx.setLineJoin(.round);ctx.setLineWidth(26)
            ctx.setStrokeColor(color.cgColor);ctx.strokePath()
            ctx.restoreGState()
        }
        if shelf || name=="middle" {arrow(-6,5,cyan);arrow(15,-5,rose)}
        if shelf || name=="front" {arrow(4,0,.white)}
        try rep.representation(using:.png,properties:[:])!.write(to:url.appendingPathComponent("\(name)@\(scale)x.png"))
    }
}
