import AppKit

// Two lines at the device's actual pixel size. macOS supplies Unicode font
// fallback; the ESP32 does not need a large CJK/emoji font in its flash.
enum ScreenTitle {
    static let width=119,height=32,byteCount=476
    static func bitmap(_ title:String) -> Data {
        let font=NSFont.systemFont(ofSize:13)
        let attributes:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:NSColor.white]
        func fits(_ text:String)->Bool { (text as NSString).size(withAttributes:attributes).width<=CGFloat(width) }
        let chars=Array(title.prefix(512).map { $0.isWhitespace ? Character(" ") : $0 })
        var tokens=[String]()
        for char in chars {
            let word=char.isASCII && (char.isLetter || char.isNumber || char=="-" || char=="_")
            if word,let last=tokens.last,let end=last.last,end.isASCII && (end.isLetter || end.isNumber || end=="-" || end=="_"),fits(last+String(char)) {
                tokens[tokens.count-1]+=String(char)
            } else { tokens.append(String(char)) }
        }
        var lines=[String](),line="",index=0
        while index<tokens.count {
            if line.isEmpty,tokens[index]==" " { index+=1;continue }
            let next=line+tokens[index]
            if fits(next) { line=next;index+=1 }
            else if line.isEmpty { index+=1;line="…";break }
            else if lines.isEmpty { lines.append(line.trimmingCharacters(in:.whitespaces));line="" }
            else { while !line.isEmpty && !fits(line+"…") { line.removeLast() };line+="…";break }
        }
        if !line.isEmpty { lines.append(line) }
        let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:1,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceWhite,bytesPerRow:width,bitsPerPixel:8)!
        memset(image.bitmapData!,0,width*height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:image)
        for (n,text) in lines.prefix(2).enumerated() {
            (text as NSString).draw(at:NSPoint(x:0,y:height-16*(n+1)),withAttributes:attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        var bits=Data(repeating:0,count:byteCount)
        for y in 0..<height { for x in 0..<width {
            if image.bitmapData![y*width+x]>=90 { let i=y*width+x;bits[i/8] |= 0x80 >> (i%8) }
        } }
        return bits
    }
    static func checksum(_ data:Data)->UInt32 { data.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } }
    static func packetLimit(withResponse:Int,withoutResponse:Int,rejected:Bool)->Int {
        rejected ? 20:min(182,max(20,min(withResponse,withoutResponse)))
    }
    static func packets(id:UUID,bitmap:Data,generation:UInt16,maxWriteBytes:Int=20)->[Data] {
        precondition(bitmap.count==byteCount)
        let limit=min(182,max(20,maxWriteBytes)),payload=limit-6
        var start=Data([0x32,1]);var uuid=id.uuid
        withUnsafeBytes(of:&uuid) { start.append(contentsOf:$0) }
        start.append(UInt8(truncatingIfNeeded:generation));start.append(UInt8(truncatingIfNeeded:generation>>8))
        var result=[start]
        for offset in stride(from:0,to:byteCount,by:payload) {
            var packet=Data([0x33,1,UInt8(truncatingIfNeeded:generation),UInt8(truncatingIfNeeded:generation>>8),UInt8(truncatingIfNeeded:offset),UInt8(truncatingIfNeeded:offset>>8)])
            packet.append(bitmap.subdata(in:offset..<min(offset+payload,byteCount)))
            if limit==20 { packet.append(Data(repeating:0,count:20-packet.count)) }
            result.append(packet)
        }
        let hash=checksum(bitmap)
        var end=Data([0x34,1,UInt8(truncatingIfNeeded:generation),UInt8(truncatingIfNeeded:generation>>8)])
        for n in stride(from:0,to:32,by:8) { end.append(UInt8(truncatingIfNeeded:hash>>n)) }
        end.append(Data(repeating:0,count:12));result.append(end);return result
    }
}
