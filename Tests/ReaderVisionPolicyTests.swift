import Foundation
import CoreGraphics

@main
struct ReaderVisionPolicyTests {
    static func main() throws {
        // A continuous chapter-local tool retains its position and rejects
        // old results even when browsing A -> B -> A or retrying one page.
        var cursor=ReaderVisionPageCursor(start:1,count:3)
        let first=cursor.revision
        precondition(cursor.index==1 && cursor.canMove(-1) && cursor.canMove(1))
        precondition(cursor.move(1) && cursor.index==2 && !cursor.canMove(1))
        precondition(!cursor.accepts(first))
        let second=cursor.revision
        precondition(!cursor.move(1) && cursor.accepts(second))
        precondition(cursor.move(-1) && cursor.index==1 && !cursor.accepts(first) && !cursor.accepts(second))
        let third=cursor.revision
        cursor.retry()
        precondition(cursor.index==1 && !cursor.accepts(third))
        precondition(cursor.move(-1) && cursor.index==0 && !cursor.canMove(-1))
        precondition(!cursor.canMove(0) && !cursor.canMove(2))
        precondition(!ReaderVisionPageCursor(start:0,count:1).canMove(1))
        precondition(!ReaderVisionPageCursor(start:0,count:0).canMove(1))
        precondition(ReaderVisionPageCursor.swipeDelta(width:-70,height:10,rtl:false)==1)
        precondition(ReaderVisionPageCursor.swipeDelta(width:70,height:10,rtl:true)==1)
        precondition(ReaderVisionPageCursor.swipeDelta(width:-70,height:10,rtl:true) == -1)
        precondition(ReaderVisionPageCursor.swipeDelta(width:4,height:3,rtl:true)==nil)
        precondition(ReaderVisionPageCursor.swipeDelta(width:80,height:90,rtl:true)==nil)
        let w = 120, h = 180
        // Detail distributed over each simulated artwork panel; solid
        // monochrome areas should no longer count as separate frames.
        func textured(_ w: Int, _ h: Int) -> [UInt8] {
            (0..<(w*h)).map { i in
                let x=i%w,y=i/w
                return (x*73+y*131+x*y*17)%19<5 ? UInt8(145) : UInt8(190)
            }
        }
        var pixels = textured(w,h)
        for y in 0..<h {
            for x in 0..<w where (57..<63).contains(x) || (87..<93).contains(y) {
                pixels[y*w+x] = 255
            }
        }
        let ltr = ReaderVisionPolicy.panels(pixels:pixels,width:w,height:h,rtl:false,aspect:1.5)
        let rtl = ReaderVisionPolicy.panels(pixels:pixels,width:w,height:h,rtl:true,aspect:1.5)
        precondition(ltr.rects.count == 4 && rtl.rects.count == 4)
        precondition(!ltr.usedFallback && !rtl.usedFallback)
        precondition(ltr.rects[0].midX < ltr.rects[1].midX)
        precondition(rtl.rects[0].midX > rtl.rects[1].midX)
        precondition(ltr.rects[0].midY < ltr.rects[2].midY)
        // User report: old IDs 1/3 on first row, 2/4/5 on second,
        // followed by full-width 6 and 7. Recursive columns are not reading order.
        let reported = [
            CGRect(x:0,y:0,width:0.45,height:0.246),
            CGRect(x:0,y:0.27,width:0.45,height:0.17),
            CGRect(x:0.46,y:0,width:0.54,height:0.245),
            CGRect(x:0.46,y:0.25,width:0.30,height:0.19),
            CGRect(x:0.76,y:0.25,width:0.24,height:0.19),
            CGRect(x:0,y:0.46,width:1,height:0.18),
            CGRect(x:0,y:0.66,width:1,height:0.34)
        ].compactMap(ReaderVisionPolicy.clipped)
        func assertOrder(_ rtl: Bool,_ expected: [Int]) {
            let actual=ReaderVisionPolicy.ordered(reported,rtl:rtl)
            precondition(actual.count == expected.count)
            for (rect,id) in zip(actual,expected) {
                precondition(abs(rect.midX-reported[id-1].midX)<0.00001 && abs(rect.midY-reported[id-1].midY)<0.00001)
            }
        }
        assertOrder(true,[3,1,5,4,2,6,7])
        assertOrder(false,[1,3,2,4,5,6,7])
        // A tall left panel facing two stacked right panels, followed by
        // a single wide "Фух" row. The owner's old IDs: 1,3,2,4,5,6.
        let staggered=[
            CGRect(x:0.59,y:0,width:0.41,height:0.15),      // 1
            CGRect(x:0,y:0,width:0.58,height:0.30),        // 2
            CGRect(x:0.59,y:0.17,width:0.41,height:0.13),   // 3
            CGRect(x:0,y:0.31,width:1,height:0.15),        // 4
            CGRect(x:0,y:0.47,width:1,height:0.31),        // 5
            CGRect(x:0,y:0.80,width:1,height:0.20)         // 6
        ]
        for (rtl,ids) in [(true,[1,3,2,4,5,6]),(false,[2,1,3,4,5,6])] {
            let sorted=ReaderVisionPolicy.ordered(staggered,rtl:rtl)
            precondition(sorted.count==ids.count)
            for (r,id) in zip(sorted,ids) {
                precondition(abs(r.midX-staggered[id-1].midX)<0.00001 && abs(r.midY-staggered[id-1].midY)<0.00001)
            }
        }
        // Five manga regions: wide first/last rows, three
        // panels in the middle (BUBBLE guide layout).
        let bands=[
            CGRect(x:0,y:0,width:1,height:0.30),
            CGRect(x:0,y:0.32,width:0.25,height:0.34),
            CGRect(x:0.27,y:0.32,width:0.38,height:0.34),
            CGRect(x:0.67,y:0.32,width:0.33,height:0.34),
            CGRect(x:0,y:0.68,width:1,height:0.32)
        ]
        let bandOrder=ReaderVisionPolicy.ordered(bands,rtl:true)
        for (r,id) in zip(bandOrder,[0,3,2,1,4]) {
            precondition(abs(r.midX-bands[id].midX)<0.00001 && abs(r.midY-bands[id].midY)<0.00001)
        }
        precondition(bandOrder.count==5)
        typealias Target=ReaderVisionPolicy.PanelNavigationTarget
        func navigation(_ page: Int,_ selected: Int?,_ delta: Int) -> Target? {
            ReaderVisionPolicy.panelNavigation(page:page,pageCount:3,selected:selected,regionCount:6,delta:delta)
        }
        precondition(navigation(0,nil,-1)==nil && navigation(0,nil,1) == .region(0))
        for index in 0..<5 { precondition(navigation(0,index,1) == .region(index+1)) }
        for index in 1..<6 { precondition(navigation(0,index,-1) == .region(index-1)) }
        precondition(navigation(0,0,-1)==nil && navigation(0,5,1) == .page(1))
        precondition(navigation(1,0,-1) == .page(0) && navigation(2,5,1)==nil)
        // Mixed dark/light, slightly offset horizontal boundary across two
        // columns; the wide panel below must not be split by the upper gutter.
        let mw=180,mh=240
        var mixed=textured(mw,mh)
        for y in 0..<mh {
            for x in 0..<mw {
                if (175..<180).contains(y) ||
                    (y<125 && (101..<109).contains(x)) ||
                    (x>=109 && (59..<64).contains(y)) ||
                    (x<105 && (123..<125).contains(y)) ||
                    (x>=105 && (126..<130).contains(y)) {
                    mixed[y*mw+x]=(x<105 && (123..<125).contains(y)) ? 0 : 255
                }
            }
        }
        let mixedResult=ReaderVisionPolicy.panels(pixels:mixed,width:mw,height:mh,rtl:true,aspect:CGFloat(mh)/CGFloat(mw))
        precondition(!mixedResult.usedFallback && mixedResult.rects.count==5)
        let m=mixedResult.rects
        precondition(m[0].midX>0.6 && m[1].midX>0.6 && m[0].midY<m[1].midY && m[2].midX<0.5)
        precondition(m[3].width>0.95 && m[3].midY>0.5 && m[4].width>0.95)
        // Wider vertical gutter must not override a confirmed horizontal row.
        var columns=textured(w,h)
        for y in 0..<h {
            for x in 0..<w where (51..<69).contains(x) || (87..<91).contains(y) {
                columns[y*w+x]=255
            }
        }
        for direction in [true,false] {
            let result=ReaderVisionPolicy.panels(pixels:columns,width:w,height:h,rtl:direction,aspect:1.5)
            precondition(result.rects.count == 4 && !result.usedFallback)
            precondition(result.rects[0].midY < result.rects[2].midY)
            precondition(abs(result.rects[0].midY-result.rects[1].midY)<0.02)
            precondition((result.rects[0].midX > result.rects[1].midX) == direction)
            precondition((result.rects[2].midX > result.rects[3].midX) == direction)
        }
        // Compact zoom has the crop's aspect ratio, inside viewport bounds.
        let viewport=CGSize(width:400,height:660)
        let narrowSource=CGRect(x:160,y:80,width:40,height:125)
        let zoom=ReaderVisionPolicy.bubblePresentation(source:narrowSource,viewport:viewport,aspect:0.32)!
        precondition(zoom.width < 100 && zoom.height > narrowSource.height)
        precondition(abs(zoom.width/zoom.height-0.32)<0.0001)
        precondition(!zoom.intersects(narrowSource))
        for source in [CGRect(x:0,y:0,width:60,height:40),
                       CGRect(x:340,y:620,width:60,height:40),
                       CGRect(x:130,y:290,width:140,height:60)] {
            let box=ReaderVisionPolicy.bubblePresentation(source:source,viewport:viewport,aspect:source.width/source.height)!
            precondition(CGRect(origin:.zero,size:viewport).contains(box))
            precondition(box.width <= viewport.width*0.68 && box.height <= viewport.height*0.43)
            precondition(!box.intersects(source))
        }
        precondition(ReaderVisionPolicy.bubblePresentation(source:narrowSource,viewport:.zero,aspect:0.32) == nil)
        let dark = pixels.map { $0 == 255 ? UInt8(0) : $0 }
        precondition(ReaderVisionPolicy.panels(pixels:dark,width:w,height:h,rtl:false,aspect:1.5).rects.count == 4)
        var thin = textured(w,h)
        for x in 0..<w { thin[70*w+x]=0 }
        for y in 71..<h { thin[y*w+50+(y-71)/12]=0 }
        let thinResult=ReaderVisionPolicy.panels(pixels:thin,width:w,height:h,rtl:false,aspect:1.5)
        precondition(thinResult.rects.count >= 3 && !thinResult.usedFallback)
        // Uniform side margin, isolated thin border, one art region.
        var margin = [UInt8](repeating:255,count:w*h)
        let artwork=textured(w,h)
        for y in 0..<h {
            for x in 29..<92 { margin[y*w+x]=artwork[y*w+x] }
            margin[y*w+27]=0; margin[y*w+93]=0
        }
        let marginResult=ReaderVisionPolicy.panels(pixels:margin,width:w,height:h,rtl:false,aspect:1.5)
        precondition(marginResult.usedFallback && marginResult.rects == [ReaderVisionPolicy.unit])
        // A narrow strip of genuine ink must not be separated as a frame.
        var narrow=textured(w,h)
        for y in 0..<h { for x in 18..<22 { narrow[y*w+x]=255 } }
        let narrowResult=ReaderVisionPolicy.panels(pixels:narrow,width:w,height:h,rtl:false,aspect:1.5)
        precondition(narrowResult.usedFallback)
        // Slanted crops can overlap narrowly, but cannot recurse into that overlap.
        for r in thinResult.rects {
            precondition(r.width >= 0.21 && r.height >= 0.10)
        }
        precondition(thinResult.rects.count == 3)
        let a=CGRect(x:0,y:0,width:0.45,height:0.4)
        let b=CGRect(x:0.47,y:0,width:0.53,height:0.4)
        precondition(ReaderVisionPolicy.merged(a,b) == CGRect(x:0,y:0,width:1,height:0.4))
        precondition(ReaderVisionPolicy.merged(a,CGRect(x:0.7,y:0.7,width:0.2,height:0.2)) == nil)
        var balloon=[UInt8](repeating:90,count:w*h)
        for y in 20..<80 { for x in 20..<80 { balloon[y*w+x]=255 } }
        for y in [35,48,61] { for x in 34..<66 { balloon[y*w+x]=0 } }
        let p=CGPoint(x:0.42,y:0.27)
        let bubble=ReaderVisionPolicy.bubbleAt(p,pixels:balloon,width:w,height:h,hints:[])!
        precondition(bubble.contains(CGPoint(x:0.2,y:0.13)) && bubble.contains(CGPoint(x:0.6,y:0.42)))
        let full = ReaderVisionPolicy.panels(pixels:[UInt8](repeating:100,count:w*h),width:w,height:h,rtl:false,aspect:1.5)
        precondition(full.usedFallback && full.rects == [ReaderVisionPolicy.unit])
        let tall = ReaderVisionPolicy.fallback(aspect:12)
        precondition(tall.usedFallback && tall.rects.count > 1)
        precondition(tall.rects.first?.minY == 0 && abs((tall.rects.last?.maxY ?? 0)-1)<0.00001)
        for i in 1..<tall.rects.count { precondition(tall.rects[i].minY <= tall.rects[i-1].maxY) }
        precondition(ReaderVisionPolicy.fallback(aspect:1_000_000).rects.count <= 32)
        precondition(ReaderVisionPolicy.panels(pixels:[],width:100,height:100,rtl:true,aspect:1).usedFallback)
        let manual = ReaderVisionPolicy.manual(from:CGPoint(x:0.9,y:0.8),to:CGPoint(x:0.2,y:0.1))
        precondition(manual != nil && abs(manual!.minX-0.2)<0.001)
        precondition(ReaderVisionPolicy.manual(from:.zero,to:CGPoint(x:0.001,y:0.001)) == nil)
        let lines = [CGRect(x:0.12,y:0.15,width:0.18,height:0.04),
                     CGRect(x:0.13,y:0.20,width:0.16,height:0.04),
                     CGRect(x:0.70,y:0.62,width:0.16,height:0.04)]
        let bubbles = ReaderVisionPolicy.bubbles(lines)
        precondition(bubbles.count == 2)
        precondition(bubbles[0].contains(lines[0]) && bubbles[0].contains(lines[1]))
        precondition(ReaderVisionPolicy.hit(bubbles,at:CGPoint(x:0.2,y:0.21)) == 0)
        precondition(ReaderVisionPolicy.hit(bubbles,at:CGPoint(x:0.5,y:0.5)) == nil)
        precondition(ReaderVisionPolicy.bubbleFallback(at:CGPoint(x:0.98,y:0.98))!.maxX == 1)
        // Old settings contain no new optional keys and can be restored.
        let original=MangaReaderOptions()
        var dictionary=try JSONSerialization.jsonObject(with:JSONEncoder().encode(original)) as! [String:Any]
        for k in ["visionTools","visionMagnifier","visionPanels","visionBubbles","visionNavigator"] { dictionary[k]=nil }
        var prefs=try JSONDecoder().decode(MangaReaderOptions.self,from:JSONSerialization.data(withJSONObject:dictionary))
        precondition(prefs.hasVisionTools && prefs.magnifierEnabled && prefs.panelsEnabled && prefs.bubblesEnabled && prefs.navigatorEnabled)
        prefs.visionPanels=false
        precondition(!prefs.panelsEnabled && prefs.magnifierEnabled && prefs.hasVisionTools)
        prefs.visionTools=false
        precondition(!prefs.hasVisionTools && !prefs.bubblesEnabled)
        prefs.visionTools=true
        precondition(!prefs.panelsEnabled && prefs.bubblesEnabled)
        prefs.visionMagnifier=false; prefs.visionBubbles=false; prefs.visionNavigator=false
        precondition(!prefs.hasVisionTools)
        let roundTrip=try JSONDecoder().decode(MangaReaderOptions.self,from:JSONEncoder().encode(prefs))
        precondition(roundTrip == prefs)
        print("Reader Vision policy tests passed")
    }
}
