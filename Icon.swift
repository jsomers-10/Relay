import AppKit
for base in [16,32,128,256,512] {
 for factor in 1...2 {
 let n=base*factor
 let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
 NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
 let ctx=NSGraphicsContext.current!.cgContext
 ctx.scaleBy(x:CGFloat(n)/100,y:CGFloat(n)/100)
 NSColor(srgbRed:0.08,green:0.11,blue:0.16,alpha:1).setFill()
 NSBezierPath(roundedRect:NSRect(x:5,y:5,width:90,height:90),xRadius:21,yRadius:21).fill()
 NSColor(srgbRed:0.37,green:0.7,blue:1,alpha:1).setFill()
 for (y,w) in [(66,52),(45,32),(24,20)] {
 NSBezierPath(roundedRect:NSRect(x:23,y:y,width:w,height:10),xRadius:4,yRadius:4).fill()
 }
 NSColor.white.setFill()
 let p=NSBezierPath();p.move(to:NSPoint(x:62,y:26));p.line(to:NSPoint(x:82,y:39));p.line(to:NSPoint(x:62,y:52));p.close();p.fill()
 try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Relay.iconset/icon_\(base)x\(base)\(factor==2 ? "@2x":"").png"))
 }
}
