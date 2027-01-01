import Foundation

/// Window-local geometry passed down only while a media surface is showing.
/// The safe rectangle comes from the live scene. On a measured phone,
/// short controls may use corner-safe areas beside the central sensor.
/// An unknown rotation or resize always falls back to the safe rectangle.
struct MediaViewport: Equatable, Sendable {
    static let standard = Self()
    private(set) var cameraRight:Bool?
    private(set) var captionInset:CGFloat = 0
    private var window:CGSize = .zero

    private init() {}

    init(_ size:CGSize, edge:CGFloat, cameraRight:Bool?, maximize:Bool) {
        guard maximize, let cameraRight, size.width.isFinite, size.height.isFinite,
              edge.isFinite, edge>=24, edge<=min(96,size.height/4),
              size.height>=280, size.width>=1.75*size.height,
              size.width>=2*edge+300 else { return }
        self.cameraRight=cameraRight
        self.captionInset=edge
        self.window=size
    }

    var expanded:Bool { cameraRight != nil }

    /// A full-height rectangular image may touch neither rounded corner.
    /// The system Home indicator is deliberately not a picture inset.
    func pictureBounds(in size:CGSize) -> CGRect {
        let edge=min(captionInset,max(0,(size.width-1)/2))
        return CGRect(x:edge,y:0,width:max(0,size.width-2*edge),height:max(0,size.height))
    }

    /// A sufficiently deep landscape inset and a known orientation let a
    /// short stack use the two lobes around the camera. Estimate the entire
    /// obscured band from the measured window, never from a product ID. An
    /// older notch or a reduced window keeps the complete sensor inset.
    private var cameraLimit:CGFloat? {
        let h=window.height
        guard expanded, captionInset>=56, captionInset<=h*0.18,
              h>=360, window.width>=h*2 else { return nil }
        let reach=ceil(max(h*0.225,captionInset*1.46))
        let limit=floor(h/2-reach)
        return limit>=98 ? limit : nil
    }

    /// The nearest corner of the rectangular touch target must fit inside
    /// the rounded screen, including a small allowance for the bevel.
    func cornerClearance(_ inset:CGFloat) -> CGFloat {
        let r=ceil(captionInset)+2
        let x=max(0,r-max(0,inset-2))
        return max(5,ceil(r-sqrt(max(0,r*r-x*x)))+2)
    }

    /// Two equal-height buttons above and two below the sensor. Matching
    /// the x coordinates keeps the bank legible in either orientation.
    func cameraButtons(in size:CGSize) -> [CGRect]? {
        guard let limit=cameraLimit,let right=cameraRight,
              abs(window.width-size.width)<0.25, abs(window.height-size.height)<0.25 else { return nil }
        let top=limit-91
        let inset=cornerClearance(top)
        guard inset<captionInset else { return nil }
        let x=right ? size.width-inset-44 : inset
        return [top,top+47,size.height-limit,size.height-limit+47].map {
            CGRect(x:x,y:$0,width:44,height:44)
        }
    }

    /// External cinema captions shorten the host from below. The camera
    /// and corners stay in window coordinates even with a short viewport.
    /// A tall scrollable rail cannot cross the sensor. A short group can
    /// use a complete, contiguous rectangle above it.
    func sideRail(in size:CGSize,trailing:Bool,compactHeight:CGFloat? = nil) -> CGRect? {
        guard let cameraRight, abs(size.width-window.width)<0.25,
              size.height<=window.height+0.25, size.height>=144 else { return nil }
        let safe=pictureBounds(in:size)
        let inset:CGFloat=5
        if trailing==cameraRight {
            guard let limit=cameraLimit, let compactHeight,
                  compactHeight>=44, compactHeight<=limit-5, limit<=size.height else { return safe }
            let top=limit-compactHeight
            let near=cornerClearance(top)
            guard near<captionInset else { return safe }
            return CGRect(x:trailing ? safe.minX:near,y:top,
                          width:size.width-near-captionInset,height:compactHeight)
        }
        let corner=cameraLimit == nil ? ceil(captionInset)+2 : cornerClearance(inset)
        let bottom=max(0,window.height-size.height)
        let lower=max(0,corner-bottom)
        let height=size.height-corner-lower
        guard height>=96 else { return safe }
        return CGRect(x:trailing ? safe.minX:inset, y:corner,
                      width:size.width-inset-captionInset, height:height)
    }
}

/// Coordinates are in the already rotated safe window. The image is never
/// stretched to justify a toolbar. One free edge is preferable to shrinking
/// the artwork, even if the two groups need to share that edge.
struct MediaDock {
    enum Mode { case hidden, sides, bands, leading, trailing, bottom, surround }
    /// Opt in only for the three short portrait commands. The extra four
    /// points per button are two side insets or a stack gap between targets.
    /// The first and last button may use the entire safe length of the rail.
    struct PortraitRail {
        let mode:Mode
        let scene:CGRect
        let first:CGRect
        let second:CGRect
        let point:CGFloat
        let cell:CGFloat

        static func fit(_ box:CGRect,_ art:CGSize,_ requested:CGFloat) -> Self? {
            let largest=Int(min(26,max(16,requested.isFinite ? requested.rounded() : 16)))
            let w=box.width,h=box.height
            // At the largest readable size that fits, reserve the least
            // artwork. Do not take any area when the controls are hidden.
            for n in stride(from:largest,through:16,by:-1) {
                let point=CGFloat(n)
                let cell=ceil(2.5*point)+4
                let band=cell+4
                var best:Self?
                func consider(_ mode:Mode,_ image:CGRect,_ a:CGRect,_ b:CGRect = .zero) {
                    let scene=CanvasSpec.fit(art,into:image)
                    guard min(scene.width,scene.height)>=44,
                          scene.width>(best?.scene.width ?? 0)+0.000001 else {return}
                    best=Self(mode:mode,scene:scene,first:a,second:b,point:point,cell:cell)
                }
                if h>=2*band-4,w>=2*band+44 {
                    let room=box.insetBy(dx:band,dy:0)
                    consider(.sides,room,CGRect(x:0,y:0,width:band,height:h),
                             CGRect(x:w-band,y:0,width:band,height:h))
                }
                if w>=2*band-4,h>=2*band+44 {
                    let room=box.insetBy(dx:0,dy:band)
                    consider(.bands,room,CGRect(x:0,y:0,width:w,height:band),
                             CGRect(x:0,y:h-band,width:w,height:band))
                }
                // In the shortest portrait preview, leave a full point
                // on both sides of the buttons. Even touching the image can
                // count as an overlapping accessibility frame.
                // StageLayout can round a nominal 90 pt down by one ulp.
                let row = n == 16 && h < band+44 ? min(cell+2,h-44) : band
                if w>=3*band-4,row>cell+1,h>=row+44 {
                    let bottom=box.divided(atDistance:row,from:.maxYEdge)
                    consider(.bottom,bottom.remainder,bottom.slice)
                }
                if h>=3*band-4,w>=band+44 {
                    let side=box.divided(atDistance:band,from:.maxXEdge)
                    consider(.trailing,side.remainder,side.slice)
                }
                if let best {return best}
            }
            return nil
        }
    }
    var portraitRail:PortraitRail? = nil

    let mode: Mode
    let scene: CGRect
    let first: CGRect
    let second: CGRect
    let caption: CGRect
    var vertical: Bool { mode == .sides || mode == .leading || mode == .trailing || mode == .surround }
    var joined: Bool { mode == .bottom || mode == .leading || mode == .trailing }

    init(_ size: CGSize, source: CGSize, visible: Bool = true,
         firstCount: Int, secondCount: Int, needsCaption: Bool = false, portraitPoint:CGFloat? = nil,
         viewport:MediaViewport = .standard) {
        let box=CGRect(origin:.zero,size:size)
        let art = source.width>0 && source.height>0 ? source : CanvasSpec.standard.size
        let full=CanvasSpec.fit(art,into:viewport.pictureBounds(in:size))
        guard visible, size.width>0, size.height>0 else {
            mode = .hidden
            scene=full
            first = .zero
            second = .zero
            caption = .zero
            return
        }
        // The mixed-size movie, illustration and portrait controls use the
        // same side limits. Keep the camera rail readable. On the free side a
        // short, narrow stack reaches past the rectangular picture bounds.
        if !needsCaption, let normalLeft=viewport.sideRail(in:size,trailing:false),
           let normalRight=viewport.sideRail(in:size,trailing:true) {
            let safe=viewport.pictureBounds(in:size)
            let portrait=firstCount==2 && secondCount==1 ? portraitPoint : nil
            let requested=portrait.flatMap { $0.isFinite ? $0 : nil } ?? 16
            let point=min(26,max(16,requested.rounded()))
            let cell=ceil(2.5*point)+4
            let band=cell+4
            let singleLeft = secondCount==0 && firstCount>0
            let total=CGFloat(firstCount+secondCount)*band
            let freeRight=viewport.cameraRight == false
            func rail(_ count:Int, trailing:Bool, normal:CGRect) -> CGRect {
                guard count==1 || count==2 else { return normal }
                return viewport.sideRail(in:size,trailing:trailing,
                                         compactHeight:CGFloat(count)*band) ?? normal
            }
            let left=rail(firstCount,trailing:false,normal:normalLeft)
            let right=rail(secondCount,trailing:true,normal:normalRight)
            let opposite=freeRight ? right : left
            let bothFit=total<=opposite.height && opposite.height<size.height
            // Join on the corner-safe free edge only when all commands fit
            // without scrolling and the camera rail would cost picture area.
            let useBoth = !singleLeft && !(bothFit && full.width>right.maxX-left.minX-2*band)
            let useLeft = useBoth || singleLeft || !freeRight
            let minX=max(safe.minX,left.minX+(useLeft ? band : 0))
            let maxX=min(safe.maxX,right.maxX-(useBoth || !useLeft ? band : 0))
            let room=CGRect(x:minX,y:0,width:max(1,maxX-minX),height:size.height)
            scene=full.minX>=minX && full.maxX<=maxX ? full : CanvasSpec.fit(art,into:room)
            let a=CGRect(x:left.minX,y:left.minY,width:min(98,scene.minX-left.minX),height:left.height)
            let side=min(98,right.maxX-scene.maxX)
            let b=CGRect(x:right.maxX-side,y:right.minY,width:side,height:right.height)
            mode=useBoth ? .sides : (useLeft ? .leading : .trailing)
            first=useLeft ? a : b
            second=useBoth ? b : .zero
            caption = .zero
            if portrait != nil {
                // A large dynamic type setting may exceed a short cinema
                // window. Fall back to the native scrolling rail then.
                let fits=useBoth ? a.height>=2*band-4 && b.height>=cell : first.height>=total-4
                if fits {
                    portraitRail=PortraitRail(mode:mode,scene:scene,first:first,second:second,
                                              point:point,cell:cell)
                }
            }
            return
        }
        if viewport.expanded {
            // Nested or transitioning geometry may not have the root width.
            // Keep both the image and controls inside the conservative host.
            let safe=viewport.pictureBounds(in:size)
            let fallback=Self(safe.size,source:art,firstCount:firstCount,secondCount:secondCount,
                              needsCaption:needsCaption,portraitPoint:portraitPoint)
            func placed(_ rect:CGRect)->CGRect {
                rect.isEmpty ? .zero : rect.offsetBy(dx:safe.minX,dy:0)
            }
            mode=fallback.mode
            scene=placed(fallback.scene)
            first=placed(fallback.first)
            second=placed(fallback.second)
            caption=placed(fallback.caption)
            if let rail=fallback.portraitRail {
                portraitRail=PortraitRail(mode:mode,scene:scene,first:first,second:second,
                                          point:rail.point,cell:rail.cell)
            }
            return
        }
        // A single stack (for example Back followed by the memory actions)
        // belongs on the leading edge. It must not reserve a vacant rail.
        if secondCount==0,firstCount>0,!needsCaption,size.width>=144,size.height>=92 {
            let width=min(98,max(48,floor(size.width-full.width)))
            mode = .leading
            let strip=box.divided(atDistance:width,from:.minXEdge)
            scene=CanvasSpec.fit(art,into:strip.remainder)
            first=strip.slice
            second = .zero
            caption = .zero
            return
        }
        if let portraitPoint,firstCount==2,secondCount==1,!needsCaption,
           let plan=PortraitRail.fit(box,art,portraitPoint) {
            portraitRail=plan
            mode=plan.mode
            scene=plan.scene
            first=plan.first
            second=plan.second
            caption = .zero
            return
        }
        let w=size.width, h=size.height
        let dx=max(0,w-full.width), dy=max(0,h-full.height)
        let edge:CGFloat=48
        let side=min(98,max(edge,floor(dx*0.5)))
        let row=min(70,max(edge,floor(dy*0.5)))
        let pairedHeight=CGFloat(max(firstCount,secondCount))*48
        let oneHeight=CGFloat(firstCount+secondCount)*48
        let smallGap:CGFloat=0.0001
        var label=CGRect.zero
        // Both rails scroll. In a short window use any spare side margin
        // before taking space from the picture for a horizontal toolbar.
        let short=pairedHeight>h || w<300 || h<200
        if w<144 || h<92 || (short && dx+smallGap<edge && dy+smallGap<edge) {
            // A transient Split View/AppKit resize must not remove all navigation.
            // Keep one scrollable rail and compare which edge costs less artwork.
            let side=box.divided(atDistance:min(edge,max(44,w-4)),from:.maxXEdge)
            let band=box.divided(atDistance:min(edge,max(44,h-4)),from:.maxYEdge)
            let a=CanvasSpec.fit(art,into:side.remainder)
            let b=CanvasSpec.fit(art,into:band.remainder)
            let useSide=a.width>b.width || (a.width==b.width && w>=h)
            mode=useSide ? .trailing : .bottom
            scene=useSide ? a : b
            first=useSide ? side.slice : band.slice
            second = .zero
        } else if dx+smallGap >= 2*edge {
            mode = .sides
            scene=full
            first=CGRect(x:full.minX-side,y:0,width:side,height:h)
            second=CGRect(x:full.maxX,y:0,width:side,height:h)
        } else if dy+smallGap >= 2*edge {
            mode = .bands
            scene=full
            first=CGRect(x:0,y:full.minY-row,width:w,height:row)
            second=CGRect(x:0,y:full.maxY,width:w,height:row)
        } else if dx+smallGap >= edge && (oneHeight<=h || short) {
            mode = .trailing
            let width=min(dx,90)
            scene=CanvasSpec.fit(art,into:CGRect(x:0,y:0,width:w-width,height:h))
            first=CGRect(x:w-width,y:0,width:width,height:h)
            second = .zero
        } else if dy+smallGap >= edge || short {
            mode = .bottom
            let height=min(68,max(edge,dy))
            scene=CanvasSpec.fit(art,into:CGRect(x:0,y:0,width:w,height:h-height))
            first=CGRect(x:0,y:h-height,width:w,height:height)
            second = .zero
        } else {
            // With neither edge free, use narrow rails. A status or explanatory
            // caption, when present, completes the U under the image.
            mode = .surround
            let bar=needsCaption ? min(64,max(44,h*0.108)) : 0
            let inside=CGRect(x:side,y:0,width:w-2*side,height:h-bar)
            scene=CanvasSpec.fit(art,into:inside)
            first=CGRect(x:0,y:0,width:side,height:h)
            second=CGRect(x:w-side,y:0,width:side,height:h)
            if bar>0 { label=CGRect(x:side,y:h-bar,width:inside.width,height:bar) }
        }
        caption=label
    }
}

/// Keep a stable hit area when a short window cannot hold two banks of buttons.
/// The image and the controls use different rectangles even during a live resize.
struct ReadingStrip {
    let frame:CGRect
    let vertical:Bool
    let scrollCaption:Bool
    let scene:CGRect
    let name:CGRect?
    let words:CGRect?

    // ReaderTopBand can expose a full advance target beside the location
    // at 232 points. Vertically keep the 44-point location, replay and
    // text rows, their 1-point seam and the 21-point lower inset.
    static func fitsOverlay(_ scene: CGRect) -> Bool {
        scene.width >= 232 && scene.height >= 3 * 44 + 1 + 21
    }

    init(_ box:CGRect,source:CGSize,marginText:Bool) {
        let wide=box.width>=148
        // Two 44-pt rows fit. Keep the first command visible if the inline
        // name, caption and menu (86 + 4 + 430 + 4 + 60) would push it out.
        let short=marginText && wide && box.width<584 && box.height>=88 && box.height<103
        let fixedText=short || (marginText && wide && box.height>=103)
        let labelHeight=fixedText ? min(92,max(short ? 44:50,floor(box.height*0.26))) : 0
        let field=CGRect(x:box.minX,y:box.minY,width:box.width,height:max(1,box.height-labelHeight))
        var column=field.divided(atDistance:min(short ? 48:54,max(44,field.width-5)),from:.maxXEdge)
        let band=field.divided(atDistance:min(48,max(44,field.height-5)),from:.maxYEdge)
        var side=CanvasSpec.fit(source,into:column.remainder)
        let row=CanvasSpec.fit(source,into:band.remainder)
        if !marginText && !Self.fitsOverlay(side) && !Self.fitsOverlay(row) {
            // A 320 x 180 window fits a full overlay beside a single 44-point
            // rail. Keeping the usual 54-point rail would clip the replay key.
            column=field.divided(atDistance:44,from:.maxXEdge)
            side=CanvasSpec.fit(source,into:column.remainder)
        }
        scrollCaption=marginText && !fixedText
        // In a single row the caption and controls share the same scroll view.
        // Prefer a wide text area to a narrow vertical strip for this layout.
        vertical=(!scrollCaption && side.width>row.width) || row.isEmpty
        frame=vertical ? column.slice : band.slice
        scene=vertical ? side : row
        if fixedText {
            let label=min(126,max(62,floor(box.width*0.25)))
            name=CGRect(x:box.minX,y:field.maxY,width:label,height:labelHeight)
            words=CGRect(x:box.minX+label+3,y:field.maxY,width:box.width-label-3,height:labelHeight)
        } else {
            name=nil
            words=nil
        }
    }
}

/// Four side commands can share the clear areas above and below the
/// camera. Long captions stay on the continuous edge of the display.
/// Reserve a larger central band for a vertical caption than for buttons.
struct ReaderEdgeLayout {
    typealias Key = ReaderMargins.Action
    let scene:CGRect
    let buttons:[Key:CGRect]
    let name,words,place:CGRect?

    init?(_ field:Playfield, viewport:MediaViewport, marginText:Bool) {
        let size=field.screen
        guard let right=viewport.cameraRight, field.topInset==0,
              field.sensorInset==viewport.captionInset, size.height>=340,
              let camera=viewport.sideRail(in:size,trailing:right),
              let free=viewport.sideRail(in:size,trailing:!right) else { return nil }
        let w=size.width,h=size.height
        let depth=viewport.captionInset
        // A full-height bank would throw away the two usable regions of
        // a deep sensor inset. Keep four controls there and all continuous
        // content on the opposite (unobstructed) edge.
        if let slots=viewport.cameraButtons(in:size) {
            // Choose the closest full-height tool column that leaves room
            // for the text. The first and last buttons approach the arcs
            // together rather than assuming a single phone's corner radius.
            let width:CGFloat = marginText ? 90 : 44
            let inset:CGFloat = marginText
                ? (3...12).lazy.map { CGFloat($0) }.first { h-2*viewport.cornerClearance($0) >= 282 } ?? 12
                : 6
            let vertical=viewport.cornerClearance(inset)
            let span=h-2*vertical
            let tagWidth:CGFloat = 14
            let sensorBand=depth+(marginText ? tagWidth+2 : 0)
            let cameraDepth=max(sensorBand,(right ? w-slots[0].minX : slots[0].maxX)+3)
            let otherDepth=max(depth,inset+width+2)
            let first=marginText ? cameraDepth : max(cameraDepth,otherDepth)
            let last=marginText ? otherDepth : first
            let room=CGRect(x:right ? last:first,y:0,width:w-first-last,height:h)
            let image=CanvasSpec.fit(field.scene.size,into:room)
            if span>=282, image.width>=232, image.height>=154 {
                let leftKeys:[Key]=[.save,.load,.hide,.previous]
                let rightKeys:[Key]=[.auto,.dialogue,.menu,.turn]
                var controls=[Key:CGRect]()
                let cameraKeys:[Key]=marginText
                    ? [.save,.load,.hide,right ? .turn:.previous] : (right ? rightKeys:leftKeys)
                for (id,rect) in zip(cameraKeys,slots) { controls[id]=rect }
                if marginText {
                    let barX=right ? inset : w-inset-width
                    let tail:[Key]=right ? [.previous,.export] : [.export,.turn]
                    let rows:[[Key]]=[[.rate,.dialogue],[.auto,.menu],tail]
                    let bottom=h-vertical-138
                    for (index,keys) in rows.enumerated() {
                        let y=bottom+CGFloat(index)*47
                        controls[keys[0]]=CGRect(x:barX,y:y,width:44,height:44)
                        controls[keys[1]]=CGRect(x:barX+width-44,y:y,width:44,height:44)
                    }
                    // Keep the place name in the safe vertical strip between
                    // the camera and the image, mirrored on rotation. The strip
                    // is stable even on lines which omit the place name.
                    let tagStart = slots[1].maxY + 4
                    let tagX = right ? image.maxX+1 : image.minX-1-tagWidth
                    place=CGRect(x:tagX,y:tagStart,width:tagWidth,height:slots[2].minY-tagStart-4)
                    name=CGRect(x:barX,y:vertical,width:width,height:52)
                    let start=vertical+56
                    words=CGRect(x:barX,y:start,width:width,height:bottom-start-4)
                    scene=image
                } else {
                    var bank=right ? leftKeys:rightKeys
                    bank.insert(contentsOf:[.export,.rate],at:2)
                    let height=min(54,floor((span-15)/6))
                    let step=(span-height)/5
                    for (index,key) in bank.enumerated() {
                        controls[key]=CGRect(x:right ? inset : w-inset-44,
                                             y:vertical+CGFloat(index)*step,width:44,height:height)
                    }
                    name=nil
                    words=nil
                    place=nil
                    // Re-centre even when the two safe tool areas differ.
                    scene=image
                }
                buttons=controls
                return
            }
        }
        // Keep each corner outside both the caption and button rectangles.
        // For the taller text stack, slide along the inner diagonal of the
        // measured corner square. No private radius or device list is used.
        let inset=marginText ? ceil(depth/3)+3 : min(free.minX,w-free.maxX)
        let vertical=marginText ? ceil(depth)-inset+5 : free.minY
        let height=h-2*vertical
        guard height >= (marginText ? 254 : 184) else { return nil }

        let narrow:CGFloat=44
        let wide:CGFloat=marginText ? 92 : 44
        let gap:CGFloat=5
        let cameraWidth=depth+narrow+gap
        let outsideWidth=max(depth,inset+wide+gap)
        let stage=CGRect(x:right ? outsideWidth : cameraWidth,y:0,
                         width:w-cameraWidth-outsideWidth,height:h)
        let image=CanvasSpec.fit(field.scene.size,into:stage)
        guard image.width>=232,image.height>=154 else { return nil }
        scene=image
        var map=[Key:CGRect]()
        let x=right ? camera.maxX-narrow : camera.minX
        let barX=right ? inset : w-inset-wide
        let main:[Key]=right ? [.save,.load,.hide,.turn] : [.save,.load,.hide,.previous]
        if marginText {
            let keyHeight=min(52,floor((h-120)/4))
            let rise=keyHeight+4
            let y0:CGFloat=6
            let y1=h-y0-keyHeight
            let anchors=[y0,y0+rise,y1-rise,y1]
            for (index,key) in main.enumerated() {
                map[key]=CGRect(x:x,y:anchors[index],width:narrow,height:keyHeight)
            }
            let start=anchors[1]+keyHeight+4
            place=CGRect(x:x+(narrow-18)/2,y:start,width:18,height:anchors[2]-start-4)
            let row:[Key]=right ? [.previous,.export] : [.export,.turn]
            let rows:[[Key]]=[[.rate,.dialogue],[.auto,.menu],row]
            let first=h-vertical-3*44-2*3
            for (j,entries) in rows.enumerated() {
                let y=first+CGFloat(j)*47
                map[entries[0]]=CGRect(x:barX,y:y,width:44,height:44)
                map[entries[1]]=CGRect(x:barX+48,y:y,width:44,height:44)
            }
            name=CGRect(x:barX,y:vertical,width:wide,height:52)
            let top=vertical+56
            words=CGRect(x:barX,y:top,width:wide,height:first-top-4)
        } else {
            let leftKeys:[Key]=[.save,.load,.hide,.previous]
            let rightKeys:[Key]=[.auto,.dialogue,.menu,.turn]
            var long=right ? rightKeys : leftKeys
            long.insert(contentsOf:[.export,.rate],at:2)
            let short=right ? leftKeys : rightKeys
            func stack(_ list:[Key],x:CGFloat,top:CGFloat,length:CGFloat) {
                let count=CGFloat(list.count)
                let height=min(54,floor((length-2*(count-1))/count))
                let step=(length-height)/(count-1)
                for (index,key) in list.enumerated() {
                    map[key]=CGRect(x:x,y:top+CGFloat(index)*step,width:44,height:height)
                }
            }
            stack(long,x:x,top:6,length:h-12)
            stack(short,x:barX,top:vertical,length:height)
            name=nil
            words=nil
            place=nil
        }
        buttons=map
    }
}

/// Build a U when the letterbox cannot contain both dialogue and controls.
struct ReadingSurround {
    let scene: CGRect
    let buttons: [ReaderMargins.Action:CGRect]
    let name: CGRect?
    let words: CGRect?
    let place: CGRect?
    let strip: ReadingStrip?

    init?(_ field:Playfield, marginText:Bool, roomy:Bool) {
        let screen=field.screen
        let needsText = marginText && !roomy &&
            !(field.dock == .bottom && field.topSpace>=44 && screen.width>=820)
        let bottomTooNarrow = field.dock == .bottom && screen.width-2*field.sensorInset < 494
        guard field.dock == .inline || needsText || bottomTooNarrow else { return nil }
        let box=CGRect(x:field.sensorInset,y:field.topInset,width:screen.width-2*field.sensorInset,
                       height:screen.height-field.bottomInset-field.topInset)
        guard box.width>0, box.height>0 else { return nil }
        let rows=box.height>=234 ? 5 : 3
        let columns=rows == 5 ? 1 : 2
        let keyWidth=min(76,max(44,floor(box.width*0.065)))
        let bank=(keyWidth+3)*CGFloat(columns)+2
        let inner=box.width-2*bank
        let source=field.scene.size
        let stage=CGRect(x:box.minX+bank,y:box.minY,width:max(0,inner),height:box.height)
        guard inner>=92, box.width>=254, box.height>=142,
              marginText || ReadingStrip.fitsOverlay(CanvasSpec.fit(source,into:stage)) else {
            let preferred=ReadingStrip(box,source:source,marginText:marginText)
            // An arbitrarily short window may not hold even one unobstructed
            // line inside the art. Use the existing edge caption until resize.
            // This fallback is local to the frame, never a preference change.
            let rail = marginText || ReadingStrip.fitsOverlay(preferred.scene)
                ? preferred : ReadingStrip(box,source:source,marginText:true)
            strip=rail
            scene=rail.scene
            name=rail.name
            words=rail.words
            buttons=[:]
            place=nil
            return
        }
        strip=nil
        let keyHeight=min(60,floor((box.height-2-3*CGFloat(rows-1))/CGFloat(rows)))
        let height=marginText ? min(132,max(52,floor(box.height*0.195))) : 0
        let center=CGRect(x:box.minX+bank,y:box.minY,width:inner,height:box.height-height)
        let fit=CanvasSpec.fit(field.scene.size,into:center)
        var grid=[ReaderMargins.Action:CGRect]()
        let left:[ReaderMargins.Action]=[.save,.load,.export,.hide,.previous]
        let right:[ReaderMargins.Action]=[.rate,.dialogue,.auto,.menu,.turn]
        let gap = min(11,(box.height-2-CGFloat(rows)*keyHeight)/CGFloat(rows-1))
        let start=box.midY-(CGFloat(rows)*keyHeight+CGFloat(rows-1)*gap)*0.5
        for (index,list) in [left,right].enumerated() {
            for (i,command) in list.enumerated() {
                let row=i/columns
                let x1=box.minX+1+CGFloat(i%columns)*(keyWidth+3)
                let x=index==0 ? x1 : box.maxX-(x1-box.minX)-keyWidth
                grid[command]=CGRect(x:x,y:start+CGFloat(row)*(keyHeight+gap),width:keyWidth,height:keyHeight)
            }
        }
        scene=fit
        buttons=grid
        var label:CGRect?
        if marginText {
            let sy=fit.maxY+2, room=box.maxY-sy-1
            let display=min(155,room)
            let y=sy+(room-display)*0.5
            if inner>=196 {
                let who=min(174,max(73,inner*0.21))
                name=CGRect(x:center.minX,y:y,width:who,height:display)
                words=CGRect(x:center.minX+who+4,y:y,width:inner-who-4,height:display)
            } else {
                let who:CGFloat=44
                name=CGRect(x:center.minX,y:y,width:who,height:display)
                words=CGRect(x:center.minX+who+3,y:y,width:inner-who-3,height:display)
            }
        } else {
            name=nil
            words=nil
        }
        if fit.minY-box.minY>=24 {
            label=CGRect(x:center.minX,y:box.minY,width:inner,height:min(36,fit.minY-box.minY-1))
        } else if let name, name.minY-fit.maxY>=25 {
            label=CGRect(x:center.minX,y:fit.maxY+1,width:inner,height:min(36,name.minY-fit.maxY-2))
        }
        place=label
    }
}

/// A zoom and its focal point expressed in coordinates of the whole plate.
/// They survive split-screen resizing and switching plates with different DPI.
struct PlateFocus {
    let zoom:CGFloat
    let center:CGPoint

    init(viewport:CGSize, content:CGSize, offset:CGPoint, scale:CGFloat, minimum:CGFloat) {
        guard viewport.width>0,viewport.height>0,content.width>0,content.height>0,
              minimum>0,scale.isFinite,minimum.isFinite,offset.x.isFinite,offset.y.isFinite else {
            zoom=1
            center=CGPoint(x:0.5,y:0.5)
            return
        }
        zoom=max(1,scale/minimum)
        center=CGPoint(x:min(1,max(0,(offset.x+viewport.width/2)/content.width)),
                       y:min(1,max(0,(offset.y+viewport.height/2)/content.height)))
    }

    func offset(viewport:CGSize, content:CGSize) -> CGPoint {
        func axis(_ focus:CGFloat,_ viewport:CGFloat,_ total:CGFloat) -> CGFloat {
            if total<=viewport { return (total-viewport)/2 }
            return max(0,min(total-viewport,total*focus-viewport/2))
        }
        return CGPoint(x:axis(center.x,viewport.width,content.width),
                       y:axis(center.y,viewport.height,content.height))
    }
}

/// Branch prompts are a separate reading surface. Keep a scrollable panel on
/// the side or underneath, whichever leaves a larger uninterrupted stage.
struct DecisionDock {
    let scene: CGRect
    let controls: CGRect
    init(_ field:Playfield) {
        let w=field.screen.width-2*field.sensorInset
        let h=field.screen.height-field.topInset-field.bottomInset
        let box=CGRect(x:field.sensorInset,y:field.topInset,width:max(1,w),height:max(1,h))
        let column=min(max(264,w*0.33),w*0.60)
        let row=min(max(160,h*0.34),h*0.61)
        let side=box.divided(atDistance:column,from:.maxXEdge)
        let bottom=box.divided(atDistance:row,from:.maxYEdge)
        let a=CanvasSpec.fit(field.scene.size,into:side.remainder)
        let b=CanvasSpec.fit(field.scene.size,into:bottom.remainder)
        let useSide=column>=228 && a.width>=b.width
        scene=useSide ? a : b
        controls=useSide ? side.slice : bottom.slice
    }
}

/// A slot is part of the picture, never a layout input. Keep the editor
/// on the right even when the user places a character on that side.
struct PortraitWorkarea {
    let scene:CGRect
    let tools:CGRect
    let options:CGRect
    let stacked:Bool
    init(_ size:CGSize,source:CGSize,hidden:Bool,viewport:MediaViewport = .standard) {
        let h=max(1,size.height)
        let picture=viewport.pictureBounds(in:size)
        let art=source.width>0 && source.height>0 ? source : CanvasSpec.standard.size
        let full=CanvasSpec.fit(art,into:picture)
        guard !hidden else {
            scene=full
            tools = .zero
            options = .zero
            stacked=false
            return
        }
        // The wide, interactive inspector stays clear of the rounded edges.
        // Only the narrow command stack may use the extra space at the side.
        let inset=viewport.captionInset
        let w=max(1,size.width-2*inset)
        let narrow=min(96,max(60,floor(w*0.115)))
        let wide=max(184,min(284,floor(w*0.232)))
        let panelX=inset+w-wide
        let lower=min(h*0.55,max(146,h-full.height))
        var strip=CGRect(x:inset,y:0,width:narrow,height:h)
        if let edge=viewport.sideRail(in:size,trailing:false), edge.height>=152 {
            // Three primary actions need 3 × 44 pt, two gaps and the insets.
            // Spend spare width on legibility only after fitting the image.
            let room=panelX-edge.minX
            let available=min(narrow,room-full.width)
            if room>52, edge.minX+52<=strip.maxX {
                strip=CGRect(x:edge.minX,y:edge.minY,width:max(52,available),height:edge.height)
            }
        }
        let left=max(picture.minX,strip.maxX)
        let column=CanvasSpec.fit(art,into:CGRect(x:left,y:picture.minY,
                width:max(0,min(picture.maxX,panelX)-left),height:picture.height))
        let upper=CanvasSpec.fit(art,into:CGRect(x:picture.minX,y:picture.minY,
                width:picture.width,height:max(0,min(picture.maxY,h-lower)-picture.minY)))
        if column.width>=upper.width && column.width>0 {
            stacked=false
            scene=column
            tools=strip
            options=CGRect(x:panelX,y:0,width:wide,height:h)
        } else {
            stacked=true
            scene=upper
            // A stacked stage has free width under the image. Two columns
            // keep up to six primary actions in reach without shrinking it.
            // Three rows of tools beside two pairs of pickers. Each tool
            // column needs 44 pt plus the grid's spacing and outer insets.
            let pairable = lower >= 156 && lower < 278 && w >= 356
            let rail:CGFloat
            if pairable {
                rail = w >= 396 ? min(200,w-296,floor(w*0.39)) : 60
            } else {
                rail = w>=384 ? min(200,floor(w*0.39)) : min(narrow,max(48,w-150))
            }
            tools=CGRect(x:inset,y:h-lower,width:rail,height:lower)
            options=CGRect(x:inset+rail,y:h-lower,width:max(1,w-rail),height:lower)
        }
    }
}
