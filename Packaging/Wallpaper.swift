import AppKit

let width: CGFloat = 664
let height: CGFloat = 420
func color(_ hex:Int, _ opacity:CGFloat = 1) -> NSColor {
    NSColor(srgbRed:CGFloat(hex >> 16)/255, green:CGFloat((hex >> 8) & 255)/255, blue:CGFloat(hex & 255)/255, alpha:opacity)
}
func word(_ value:String,_ y:CGFloat, size:CGFloat, weight:NSFont.Weight, ink:NSColor, tracking:CGFloat = 0, rounded:Bool = false) {
    var font = NSFont.systemFont(ofSize:size,weight:weight)
    if rounded, let descriptor=font.fontDescriptor.withDesign(.rounded) { font = NSFont(descriptor:descriptor,size:size)! }
    let attrs:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:ink,.kern:tracking]
    let text=value as NSString
    let size=text.size(withAttributes:attrs)
    text.draw(at:NSPoint(x:round((width-size.width)/2),y:round(height-y-size.height/2)),withAttributes:attrs)
}
func render(_ scale:Int) throws {
    let factor=CGFloat(scale)
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(width*factor),pixelsHigh:Int(height*factor),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    bitmap.size=NSSize(width:width,height:height)
    NSGraphicsContext.saveGraphicsState()
    let ctx=NSGraphicsContext(bitmapImageRep:bitmap)!
    NSGraphicsContext.current=ctx
    let g=ctx.cgContext
    if g.ctm.a < factor { g.scaleBy(x:factor,y:factor) }
    let screen = NSRect(x:0,y:0,width:width,height:height)
    NSGradient(colors:[color(0xe4f6ef),color(0xf9fcfb),color(0xf3fbf9)])!.draw(in:screen,angle:76)
    for (x,y) in [(0.0,420.0),(664.0,0.0)] {
        let c = NSPoint(x:x,y:y)
        NSGradient(colors:[color(0x43dfae,0.18),color(0x42c794,0)])!.draw(fromCenter:c,radius:0,toCenter:c,radius:225,options:[])
        for n in 0...6 {
            let r = CGFloat(60+n*17)
            let path=NSBezierPath(ovalIn:NSRect(x:c.x-r,y:c.y-r,width:2*r,height:2*r))
            path.lineWidth=0.85
            color(0x008a6b,0.105-CGFloat(n)*0.012).setStroke()
            path.stroke()
        }
    }
    word("Wacli Bar",55,size:34,weight:.bold,ink:color(0x123832),tracking:-0.8,rounded:true)
    word("Drag Wacli Bar to Applications to install.",94,size:16,weight:.medium,ink:color(0x44635e),tracking:-0.15)
    let mid=height-203
    g.setLineCap(.round)
    g.setLineJoin(.round)
    for i in 0..<3 {
        let x=282+CGFloat(10*i)
        g.setFillColor(color(0x009d75,0.22+CGFloat(i)*0.2).cgColor)
        g.fillEllipse(in:CGRect(x:x-2.4,y:mid-2.4,width:4.8,height:4.8))
    }
    g.setStrokeColor(color(0x009773).cgColor)
    g.setLineWidth(4.8)
    g.move(to:CGPoint(x:313,y:mid))
    g.addLine(to:CGPoint(x:375,y:mid))
    g.move(to:CGPoint(x:358,y:mid+17))
    g.addLine(to:CGPoint(x:375,y:mid))
    g.addLine(to:CGPoint(x:358,y:mid-17))
    g.strokePath()
    g.setStrokeColor(color(0x1c7561,0.13).cgColor)
    g.setLineWidth(1)
    g.move(to:CGPoint(x:90,y:height-325.5))
    g.addLine(to:CGPoint(x:574,y:height-325.5))
    g.strokePath()
    word("Once open, look for the speech bubble in your menu bar.",355,size:14,weight:.medium,ink:color(0x345751))
    word("VERSION 2.3    /    macOS 15+    /    UNIVERSAL",385,size:10.5,weight:.semibold,ink:color(0x38766a),tracking:1.05)
    NSGraphicsContext.restoreGraphicsState()
    let name = "Install" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name))
}
try render(1)
try render(2)
