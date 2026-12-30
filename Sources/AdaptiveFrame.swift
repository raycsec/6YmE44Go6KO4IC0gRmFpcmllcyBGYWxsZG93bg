import Foundation

/// Coordinates are in the already rotated safe window. The image is never
/// stretched to justify a toolbar. One free edge is preferable to shrinking
/// the artwork, even if the two groups need to share that edge.
struct MediaDock {
    enum Mode { case hidden, sides, bands, trailing, bottom, surround }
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
    var vertical: Bool { mode == .sides || mode == .trailing || mode == .surround }
    var joined: Bool { mode == .bottom || mode == .trailing }

    init(_ size: CGSize, source: CGSize, visible: Bool = true,
         firstCount: Int, secondCount: Int, needsCaption: Bool = false, portraitPoint:CGFloat? = nil) {
        let box=CGRect(origin:.zero,size:size)
        let art = source.width>0 && source.height>0 ? source : CanvasSpec.standard.size
        let full=CanvasSpec.fit(art,into:box)
        guard visible, size.width>0, size.height>0 else {
            mode = .hidden
            scene=full
            first = .zero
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

/// Build a U when the letterbox cannot contain both dialogue and controls.
/// Keep the camera and Home areas out of all hit targets, including in Split View.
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

/// The live portrait editor has several three-column rows, unlike the
/// single buttons on a picture viewer. Compare side and lower docking with
/// the actual image aspect, keeping all three touch targets at least 44 pt.
struct PortraitWorkarea {
    let scene:CGRect
    let tools:CGRect
    let options:CGRect
    let stacked:Bool
    init(_ size:CGSize,source:CGSize,hidden:Bool,optionsOnRight:Bool) {
        let w=max(1,size.width), h=max(1,size.height)
        let whole=CGRect(x:0,y:0,width:w,height:h)
        guard !hidden else {
            scene=CanvasSpec.fit(source,into:whole)
            tools = .zero
            options = .zero
            stacked=false
            return
        }
        let narrow=min(96,max(60,floor(w*0.115)))
        let wide=max(184,min(284,floor(w*0.232)))
        let spareHeight=h-CanvasSpec.fit(source,into:whole).height
        let lower=min(h*0.55,max(146,spareHeight))
        let column=CanvasSpec.fit(source,into:CGRect(x:optionsOnRight ? narrow:wide,y:0,
                                                     width:max(0,w-wide-narrow),height:h))
        let upper=CanvasSpec.fit(source,into:CGRect(x:0,y:0,width:w,height:h-lower))
        if column.width>=upper.width && column.width>0 {
            stacked=false
            scene=column
            tools=CGRect(x:optionsOnRight ? 0:w-narrow,y:0,width:narrow,height:h)
            options=CGRect(x:optionsOnRight ? w-wide:0,y:0,width:wide,height:h)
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
            tools=CGRect(x:0,y:h-lower,width:rail,height:lower)
            options=CGRect(x:rail,y:h-lower,width:max(1,w-rail),height:lower)
        }
    }
}
