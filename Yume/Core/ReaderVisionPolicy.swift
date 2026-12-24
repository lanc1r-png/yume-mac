import Foundation
import CoreGraphics

/// A chapter-local cursor shared by tap-to-zoom and magnifier. Revisions
/// distinguish retries and round trips to the same page from stale tasks.
struct ReaderVisionPageCursor {
    let count: Int
    private(set) var index: Int
    private(set) var revision: UInt64 = 0

    init(start: Int, count: Int) {
        self.count=max(0,count)
        index=min(max(0,start),max(0,count-1))
    }

    func canMove(_ delta: Int) -> Bool {
        (delta == -1 || delta == 1) && (0..<count).contains(index+delta)
    }

    @discardableResult mutating func move(_ delta: Int) -> Bool {
        guard canMove(delta) else { return false }
        index+=delta
        revision &+= 1
        return true
    }

    mutating func retry() { revision &+= 1 }
    func accepts(_ value: UInt64) -> Bool { value==revision }

    static func swipeDelta(width: CGFloat, height: CGFloat, rtl: Bool) -> Int? {
        guard abs(width)>=50,abs(width)>abs(height)*1.35 else { return nil }
        return ((width<0) != rtl) ? 1 : -1
    }
}

/// Unit, top-left-origin image rectangles; preserve source reading direction.
enum ReaderVisionPolicy {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    static func clipped(_ rect: CGRect) -> CGRect? {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        let r = rect.standardized.intersection(unit)
        return r.isNull || r.width < 0.015 || r.height < 0.015 ? nil : r
    }

    static func manual(from a: CGPoint, to b: CGPoint) -> CGRect? {
        clipped(CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y)))
    }

    static func ordered(_ input: [CGRect], rtl: Bool) -> [CGRect] {
        // Find complete horizontal bands before considering columns. If a
        // tall frame spans two stacked neighbors, no horizontal cut exists
        // there: read the right column as a unit (or left column in LTR).
        func partition(_ rects: [CGRect], horizontal: Bool) -> ([CGRect],[CGRect])? {
            let sorted=rects.sorted {
                let a=horizontal ? $0.midY : $0.midX
                let b=horizontal ? $1.midY : $1.midX
                if a != b { return a < b }
                return horizontal ? $0.midX < $1.midX : $0.midY < $1.midY
            }
            guard sorted.count>1 else { return nil }
            for i in 1..<sorted.count {
                let first=Array(sorted[..<i]), second=Array(sorted[i...])
                let end=first.map { horizontal ? $0.maxY : $0.maxX }.max()!
                let start=second.map { horizontal ? $0.minY : $0.minX }.min()!
                let size=sorted.map { horizontal ? $0.height : $0.width }.min()!
                // Small crop overlap around slanted borders is allowed;
                // never split a group across the body of a tall/wide panel.
                let tolerance=min(0.055,size*0.35)
                if end<=start+tolerance { return (first,second) }
            }
            return nil
        }
        func traverse(_ rects: [CGRect]) -> [CGRect] {
            guard rects.count>1 else { return rects }
            if let (top,bottom)=partition(rects,horizontal:true) {
                return traverse(top)+traverse(bottom)
            }
            if let (left,right)=partition(rects,horizontal:false) {
                return rtl ? traverse(right)+traverse(left) : traverse(left)+traverse(right)
            }
            // Irregular overlapping layouts: conservative top-edge grouping.
            // Keep a deterministic order, never drop or duplicate a region.
            var remaining=rects.sorted {
                if $0.minY != $1.minY { return $0.minY < $1.minY }
                return $0.minX < $1.minX
            }
            var result: [CGRect]=[]
            while let first=remaining.first {
                func sameRow(_ candidate: CGRect) -> Bool {
                    let h=min(first.height,candidate.height)
                    let overlap=min(first.maxY,candidate.maxY)-max(first.minY,candidate.minY)
                    return candidate.minY-first.minY<=min(0.08,max(0.012,h*0.35)) && overlap>=h*0.35
                }
                result += remaining.filter(sameRow).sorted {
                    if $0.midX == $1.midX { return $0.minY < $1.minY }
                    return rtl ? $0.midX > $1.midX : $0.midX < $1.midX
                }
                remaining.removeAll(where:sameRow)
            }
            return result
        }
        return traverse(input.compactMap(clipped))
    }

    enum PanelNavigationTarget: Equatable {
        case region(Int), page(Int)
    }

    /// Controls follow the numbered sequence, independently of manga layout.
    static func panelNavigation(page: Int, pageCount: Int, selected: Int?, regionCount: Int, delta: Int) -> PanelNavigationTarget? {
        guard delta == -1 || delta == 1, page>=0, page<pageCount else { return nil }
        if let selected, (0..<max(0,regionCount)).contains(selected+delta) {
            return .region(selected+delta)
        }
        if selected == nil, delta == 1, regionCount>0 { return .region(0) }
        let next=page+delta
        return (0..<pageCount).contains(next) ? .page(next) : nil
    }

    /// Exact size of the enlarged image, not a full-width presentation card.
    /// Reserve room for a dismiss control outside its top-right corner.
    static func bubblePresentation(source: CGRect, viewport: CGSize, aspect: CGFloat) -> CGRect? {
        guard viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 48, viewport.height > 58,
              source.width > 0, source.height > 0, aspect.isFinite, aspect > 0 else { return nil }
        let margin: CGFloat = 24
        let bounds = CGRect(x:margin,y:margin+10,width:viewport.width-2*margin,height:viewport.height-2*margin-10)
        let maxW = min(bounds.width,viewport.width*0.68)
        let maxH = min(bounds.height,viewport.height*0.43)
        let desiredW = max(100,source.width*2.7)
        let w = min(desiredW,maxW,maxH*aspect)
        let h = w/aspect
        guard w > 0,h > 0 else { return nil }
        let gap: CGFloat = 16
        func clamp(_ x: CGFloat,_ y: CGFloat) -> CGRect {
            CGRect(x:min(max(x,bounds.minX),bounds.maxX-w),
                   y:min(max(y,bounds.minY),bounds.maxY-h),width:w,height:h)
        }
        let candidates = [
            clamp(source.maxX+gap,source.midY-h/2),
            clamp(source.minX-gap-w,source.midY-h/2),
            clamp(source.midX-w/2,source.maxY+gap),
            clamp(source.midX-w/2,source.minY-gap-h)
        ]
        func overlap(_ r: CGRect) -> CGFloat {
            let i = r.intersection(source)
            return i.isNull ? 0 : i.width*i.height
        }
        return candidates.min {
            let a=overlap($0), b=overlap($1)
            if a != b { return a < b }
            return hypot($0.midX-source.midX,$0.midY-source.midY) <
                   hypot($1.midX-source.midX,$1.midY-source.midY)
        }
    }

    struct PanelResult {
        let rects: [CGRect]
        let usedFallback: Bool
    }

    /// Conservative panel geometry, not semantic artwork recognition.
    /// Detection uses disjoint cores; overlap is added only for display crops.
    /// Favor a complete larger panel over a speculative split through artwork.
    static func panels(pixels: [UInt8], width: Int, height: Int, rtl: Bool, aspect: CGFloat) -> PanelResult {
        guard width >= 24, height >= 24, width <= 640, height <= 1024,
              pixels.count == width * height else { return fallback(aspect: aspect) }
        struct Region {
            let x: Int, y: Int, w: Int, h: Int
            var left = 0, right = 0, top = 0, bottom = 0
        }
        struct Cut {
            let start: Int, end: Int
            let horizontal: Bool
            let weight: Double
            var overlap = 0
        }
        // Minimum core size is relative to the source PAGE, not the recursive
        // parent. Wide/tall pages still permit short but meaningful panels.
        let minW = max(12, Int((Double(width) * 0.22).rounded()))
        let minH = max(12, Int(min(Double(height)*0.11, Double(width)*0.19).rounded()))

        // Integral map of local image detail. A single high contrast border,
        // smooth gradient or uniform gray is not evidence of a readable panel.
        let pitch = width + 1
        var detail = [Int](repeating: 0, count: pitch * (height+1))
        for y in 0..<height {
            if Task.isCancelled { return fallback(aspect: aspect) }
            var sum = 0
            for x in 0..<width {
                let v = Int(pixels[y*width+x])
                let dx = x+1 < width ? abs(v-Int(pixels[y*width+x+1])) : 0
                let dy = y+1 < height ? abs(v-Int(pixels[(y+1)*width+x])) : 0
                if max(dx,dy) >= 22 { sum += 1 }
                detail[(y+1)*pitch+x+1] = detail[y*pitch+x+1]+sum
            }
        }
        func edges(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Int {
            detail[(y+h)*pitch+x+w] - detail[y*pitch+x+w] -
                detail[(y+h)*pitch+x] + detail[y*pitch+x]
        }
        func content(_ r: Region) -> Bool {
            guard r.w >= minW, r.h >= minH else { return false }
            let pad = max(2,min(r.w,r.h)/16)
            let x=r.x+pad, y=r.y+pad, w=r.w-2*pad, h=r.h-2*pad
            guard w>=5,h>=5,edges(x,y,w,h)*1000 >= w*h*18 else { return false }
            // Require detail distributed across the interior rather than just
            // an edge, a few letters or a skinny strip of a neighbor.
            var occupied = 0, rows = Set<Int>(), columns = Set<Int>()
            for iy in 0..<5 {
                for ix in 0..<5 {
                    let a=x+w*ix/5, b=x+w*(ix+1)/5
                    let c=y+h*iy/5, d=y+h*(iy+1)/5
                    if edges(a,c,b-a,d-c)*1000 >= (b-a)*(d-c)*35 {
                        occupied += 1; rows.insert(iy); columns.insert(ix)
                    }
                }
            }
            return occupied>=5 && rows.count>=3 && columns.count>=3
        }
        func children(_ r: Region, _ c: Cut) -> (Region, Region) {
            if c.horizontal {
                return (
                    Region(x:r.x,y:r.y,w:r.w,h:c.start,left:r.left,right:r.right,top:r.top,bottom:c.overlap),
                    Region(x:r.x,y:r.y+c.end,w:r.w,h:r.h-c.end,left:r.left,right:r.right,top:c.overlap,bottom:r.bottom)
                )
            }
            return (
                Region(x:r.x,y:r.y,w:c.start,h:r.h,left:r.left,right:c.overlap,top:r.top,bottom:r.bottom),
                Region(x:r.x+c.end,y:r.y,w:r.w-c.end,h:r.h,left:c.overlap,right:r.right,top:r.top,bottom:r.bottom)
            )
        }
        func bestCut(_ r: Region, horizontal: Bool) -> Cut? {
            let count = horizontal ? r.h : r.w
            let span = horizontal ? r.w : r.h
            let margin = max(8, horizontal ? minH : minW, Int(Double(count)*0.14))
            guard count > margin*2+3, span>=24 else { return nil }
            var best: Cut?
            func consider(_ c: Cut) {
                guard c.weight > (best?.weight ?? -1) else { return }
                let (a,b)=children(r,c)
                guard content(a),content(b) else { return }
                best=c
            }
            func pixel(_ i: Int, _ j: Int) -> UInt8 {
                pixels[(horizontal ? r.y+i : r.y+j)*width+(horizontal ? r.x+j : r.x+i)]
            }
            func solid(_ i: Int) -> Bool {
                var light=0,dark=0
                for j in 0..<span {
                    let p=pixel(i,j)
                    if p>=229 { light+=1 }
                    if p<=26 { dark+=1 }
                }
                return max(light,dark)*100>=span*96
            }
            var runStart: Int?
            func evaluate(_ a: Int, _ b: Int) {
                let thickness=b-a
                // A band that continues outside the search range is a margin,
                // not an independently confirmed separator.
                guard thickness>=max(2,count/160),
                      thickness<=min(count*19/100,40),
                      !(a==margin && solid(a-1)),
                      !(b==count-margin && solid(b)) else { return }
                consider(Cut(start:a,end:b,horizontal:horizontal,
                             weight:0.32+Double(thickness)/Double(count)+(horizontal ? 0.04 : 0)))
            }
            for i in margin..<(count-margin) {
                if solid(i) { if runStart==nil { runStart=i } }
                else if let a=runStart { evaluate(a,i); runStart=nil }
            }
            if let a=runStart { evaluate(a,count-margin) }
            if best != nil { return best }
            // A row boundary can alternate between a dark panel border
            // and a light gutter, with a small step where columns meet.
            // Require continuous evidence in each fifth rather than treating
            // an arbitrary white/black strip or a gradient as a divider.
            if horizontal {
                let drift=max(2,min(6,count/60))
                let scanStart=max(8,margin-drift), scanEnd=min(count-8,count-margin+drift)
                if scanEnd>scanStart {
                    var evidence=[[Int]](repeating:[Int](repeating:0,count:5),count:count)
                    var totals=[Int](repeating:0,count:5)
                    for j in stride(from:0,to:span,by:2) { totals[min(4,j*5/span)]+=1 }
                    for i in scanStart..<scanEnd {
                        if Task.isCancelled { return nil }
                        for j in stride(from:0,to:span,by:2) {
                            let p=Int(pixel(i,j))
                            guard p<=32 || p>=223 else { continue }
                            let a=max(abs(p-Int(pixel(i-4,j))),abs(p-Int(pixel(i-8,j))))
                            let b=max(abs(p-Int(pixel(i+4,j))),abs(p-Int(pixel(i+8,j))))
                            if a>=48 && b>=48 { evidence[i][min(4,j*5/span)]+=1 }
                        }
                    }
                    for i in margin..<(count-margin) {
                        let lo=max(scanStart,i-drift), hi=min(scanEnd-1,i+drift)
                        guard hi>=lo else { continue }
                        var hits=0, strong=0, valid=true
                        var offsets=[Int]()
                        for part in 0..<5 {
                            var at=i, peak=0
                            for y in lo...hi {
                                if evidence[y][part]>peak || (evidence[y][part]==peak && abs(y-i)<abs(at-i)) {
                                    peak=evidence[y][part]; at=y
                                }
                            }
                            if peak*100<totals[part]*60 { valid=false; break }
                            if peak*100>=totals[part]*75 { strong+=1 }
                            hits+=peak; offsets.append(at)
                        }
                        let samples=totals.reduce(0,+)
                        guard valid,strong>=4,hits*100>=samples*82 else { continue }
                        let mid=offsets.sorted()[2]
                        let spread=(offsets.max() ?? mid)-(offsets.min() ?? mid)
                        guard mid>=margin,mid<count-margin,spread<=drift*2 else { continue }
                        // A well supported full-width row should be split
                        // before a strong vertical gutter crossing that row.
                        let overlap=max(2,max(mid-(offsets.min() ?? mid),(offsets.max() ?? mid)-mid)+2)
                        let score=0.53+Double(hits)/Double(samples)*0.05-Double(spread)*0.001
                        consider(Cut(start:mid,end:mid,horizontal:true,weight:score,overlap:overlap))
                    }
                }
                if best != nil { return best }
            }
            // A thin/slanted separator must span essentially the whole core,
            // with contrast along its length, not just some dark illustration.
            for slope in [0.0,-0.04,0.04,-0.07,0.07,-0.10,0.10,-0.14,0.14,-0.18,0.18] {
                if Task.isCancelled { return nil }
                let shift=abs(Int((Double(span-1)*slope/2).rounded()))
                for i in margin..<(count-margin) {
                    let lo=i-shift-2, hi=i+shift+2
                    guard lo>=max(2,margin*65/100),hi<count-max(2,margin*65/100) else { continue }
                    var hits=0, contrast=0, samples=0
                    var fifths=[0,0,0,0,0]
                    for j in stride(from:0,to:span,by:2) {
                        let k=i+Int((Double(j)-Double(span-1)/2)*slope)
                        let line=min(pixel(k-2,j),pixel(k-1,j),pixel(k,j),pixel(k+1,j),pixel(k+2,j))
                        if line<110 {
                            hits+=1; fifths[min(4,j*5/span)]+=1
                            if max(pixel(max(0,k-5),j),pixel(min(count-1,k+5),j))>135 { contrast+=1 }
                        }
                        samples+=1
                    }
                    guard hits*100>=samples*85,contrast*100>=samples*62,
                          fifths.allSatisfy({ $0*100>=max(1,samples/5)*70 }) else { continue }
                    let score=Double(hits)/Double(samples)*0.10+Double(contrast)/Double(samples)*0.05 +
                        (horizontal ? 0.025 : 0)-abs(slope)*0.05
                    // Disjoint recursive cores meet at the center. Only final
                    // image crops overlap to preserve slanted corners.
                    consider(Cut(start:i,end:i,horizontal:horizontal,weight:score,overlap:shift+2))
                }
            }
            return best
        }
        func normalized(_ r: Region) -> CGRect {
            let x=max(0,r.x-r.left), y=max(0,r.y-r.top)
            let right=min(width,r.x+r.w+r.right), bottom=min(height,r.y+r.h+r.bottom)
            return CGRect(x:CGFloat(x)/CGFloat(width),y:CGFloat(y)/CGFloat(height),
                          width:CGFloat(right-x)/CGFloat(width),height:CGFloat(bottom-y)/CGFloat(height))
        }
        func split(_ r: Region, depth: Int) -> [CGRect] {
            guard depth<5,!Task.isCancelled else { return [normalized(r)] }
            let horizontal=bestCut(r,horizontal:true)
            // Confirmed continuous bands precede columns; a weaker slanted
            // hypothesis still competes on confidence with a vertical gutter.
            let cut: Cut?
            if let horizontal, horizontal.weight>=0.35 { cut=horizontal }
            else {
                cut=[horizontal,bestCut(r,horizontal:false)].compactMap{$0}.max(by:{$0.weight<$1.weight})
            }
            guard let c=cut else { return [normalized(r)] }
            let (a,b)=children(r,c)
            let first=split(a,depth:depth+1), second=split(b,depth:depth+1)
            return first+second
        }
        let root=Region(x:0,y:0,w:width,h:height)
        guard content(root) else { return fallback(aspect:aspect) }
        let found=split(root,depth:0)
        return found.count>1 ? PanelResult(rects:ordered(found,rtl:rtl),usedFallback:false) : fallback(aspect:aspect)
    }

    /// Correction for adjacent mis-split frames. Distant regions are not
    /// eligible, so a union cannot accidentally span an unrelated page row.
    static func merged(_ a: CGRect, _ b: CGRect) -> CGRect? {
        let xOverlap=min(a.maxX,b.maxX)-max(a.minX,b.minX)
        let yOverlap=min(a.maxY,b.maxY)-max(a.minY,b.minY)
        let vertical=yOverlap>=min(a.height,b.height)*0.45 && xOverlap >= -0.06
        let horizontal=xOverlap>=min(a.width,b.width)*0.45 && yOverlap >= -0.06
        guard vertical || horizontal else { return nil }
        return clipped(a.union(b))
    }

    static func fallback(aspect: CGFloat) -> PanelResult {
        guard aspect.isFinite, aspect > 2.6 else { return PanelResult(rects:[unit], usedFallback:true) }
        let count = min(32,max(2,Int(min(32,ceil(aspect/1.7)))))
        let height = 1 / CGFloat(count)
        return PanelResult(rects:(0..<count).map { i in
            let y = max(0, CGFloat(i)*height-height*0.06)
            return CGRect(x:0,y:y,width:1,height:min(1-y,height*1.12))
        },usedFallback:true)
    }

    /// Vision rectangles describe text geometry, not bubble boundaries. Merge
    /// close lines, then conservatively pad; user may select a custom rectangle.
    static func bubbles(_ lines: [CGRect]) -> [CGRect] {
        var groups: [CGRect] = []
        for line in lines.prefix(180).compactMap(clipped).sorted(by: { $0.minY < $1.minY }) {
            var combined = line
            var i = 0
            while i < groups.count {
                let g = groups[i]
                let overlap = min(combined.maxX,g.maxX)-max(combined.minX,g.minX)
                let gap = max(0,max(combined.minY,g.minY)-min(combined.maxY,g.maxY))
                if overlap > min(combined.width,g.width)*0.25 && gap < min(0.040,max(line.height,g.height)*1.25) &&
                    combined.union(g).height < 0.40 {
                    combined = combined.union(groups.remove(at:i)); i = 0
                } else { i += 1 }
            }
            groups.append(combined)
        }
        return groups.compactMap { clipped($0.insetBy(dx:-max(0.018,$0.width*0.20), dy:-max(0.012,$0.height*0.25))) }
    }

    static func hit(_ rects: [CGRect], at point: CGPoint) -> Int? {
        rects.indices.filter { rects[$0].contains(point) }.min {
            rects[$0].width * rects[$0].height < rects[$1].width * rects[$1].height
        }
    }

    /// Find a bounded light speech-balloon interior around the actual tap.
    /// A dark contour is a barrier; leaking into page background is rejected.
    static func bubbleAt(_ point: CGPoint, pixels: [UInt8], width w: Int, height h: Int, hints: [CGRect]) -> CGRect? {
        guard w > 8, h > 8, w <= 640, h <= 1024, pixels.count == w*h else { return bubbleFallback(at:point) }
        let x = min(w-1,max(0,Int(point.x*CGFloat(w))))
        let y = min(h-1,max(0,Int(point.y*CGFloat(h))))
        var seen = [Bool](repeating:false,count:w*h)
        var seeds: [Int] = []
        for radius in 0...8 {
            for dy in -radius...radius {
                for dx in -radius...radius where max(abs(dx),abs(dy)) == radius {
                    let a=x+dx,b=y+dy
                    if a>=0,a<w,b>=0,b<h,pixels[b*w+a]>=215 { seeds.append(b*w+a) }
                }
            }
            if seeds.count >= 8 { break }
        }
        let maximum = w*h/5
        for seed in seeds.prefix(24) where !seen[seed] {
            var queue=[seed], head=0
            seen[seed]=true
            var l=w,r=0,t=h,b=0
            var edge=false
            while head < queue.count && queue.count <= maximum {
                if head % 1024 == 0 && Task.isCancelled { return nil }
                let i=queue[head]; head+=1
                let xx=i%w, yy=i/w
                l=min(l,xx); r=max(r,xx); t=min(t,yy); b=max(b,yy)
                if xx==0 || xx==w-1 || yy==0 || yy==h-1 { edge=true }
                for n in [xx>0 ? i-1 : -1,xx<w-1 ? i+1 : -1,yy>0 ? i-w : -1,yy<h-1 ? i+w : -1] where n>=0 {
                    if !seen[n] && pixels[n]>=215 { seen[n]=true; queue.append(n) }
                }
            }
            let area=(r-l+1)*(b-t+1)
            if !edge, queue.count<=maximum, queue.count>=max(24,w*h/1200),
               r-l>=w/40,b-t>=h/60,area<=w*h/3,
               l-3<=x,x<=r+3,t-3<=y,y<=b+3 {
                let rect=CGRect(x:CGFloat(l)/CGFloat(w),y:CGFloat(t)/CGFloat(h),
                                width:CGFloat(r-l+1)/CGFloat(w),height:CGFloat(b-t+1)/CGFloat(h))
                return clipped(rect.insetBy(dx:-0.012,dy:-0.012))
            }
        }
        if let hit=hit(hints,at:point) { return hints[hit] }
        return bubbleFallback(at:point)
    }

    static func bubbleFallback(at p: CGPoint) -> CGRect? {
        clipped(CGRect(x:p.x-0.18,y:p.y-0.10,width:0.36,height:0.20))
    }
}
