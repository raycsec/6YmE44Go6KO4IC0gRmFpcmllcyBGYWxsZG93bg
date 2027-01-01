import Foundation

/// Allocates a menu at opposite edges of the actual safe window. A menu
/// cell has a definite size in both axes, even inside a scrolling rail.
struct MenuWorkarea {
    struct Rail {
        let slot: CGRect
        let cell: CGSize
        let vertical: Bool
        let count: Int
        var content: CGFloat { CGFloat(count) * ((vertical ? cell.height : cell.width) + 4) }
        var scrolls: Bool { content > (vertical ? slot.height : slot.width) + 0.001 }
    }

    let scene: CGRect
    let first: Rail
    let second: Rail

    init(_ size: CGSize, source: CGSize, counts: (Int,Int), bilingual: Bool, hidden: Bool,
         viewport:MediaViewport = .standard) {
        let box=CGRect(origin:.zero,size:size)
        let original=source.width > 0 && source.height > 0 ? source : CanvasSpec.standard.size
        let full=CanvasSpec.fit(original,into:viewport.pictureBounds(in:size))
        let w=size.width, h=size.height
        let minimum: CGFloat = bilingual ? 96 : 80
        let ideal: CGFloat = bilingual ? 176 : 156
        // Visible title and chapter menus never opt in. This case is the
        // music room, with two individually scrollable variable-height lists.
        if viewport.expanded {
            if !hidden, let left=viewport.sideRail(in:size,trailing:false),
               let right=viewport.sideRail(in:size,trailing:true),
               right.maxX-left.minX>=2*minimum+60 {
                let room=CGRect(x:left.minX+minimum,y:0,width:right.maxX-left.minX-2*minimum,height:h)
                scene=CanvasSpec.fit(original,into:room)
                func column(_ n:Int,_ slot:CGRect,_ length:CGFloat,atEnd:Bool) -> Rail {
                    let width=min(ideal,max(minimum,floor(length)))
                    let height=min(70,max(44,floor(slot.height/CGFloat(max(1,n)))-4))
                    let frame=CGRect(x:atEnd ? slot.maxX-width : slot.minX,y:slot.minY,
                                     width:width,height:slot.height)
                    return Rail(slot:frame,cell:CGSize(width:width-4,height:height),vertical:true,count:n)
                }
                first=column(counts.0,left,scene.minX-left.minX,atEnd:false)
                second=column(counts.1,right,right.maxX-scene.maxX,atEnd:true)
            } else {
                let safe=viewport.pictureBounds(in:size)
                let fallback=Self(safe.size,source:original,counts:counts,bilingual:bilingual,hidden:hidden)
                func placed(_ rail:Rail) -> Rail {
                    Rail(slot:rail.slot.isEmpty ? .zero : rail.slot.offsetBy(dx:safe.minX,dy:0),
                         cell:rail.cell, vertical:rail.vertical,count:rail.count)
                }
                first=placed(fallback.first)
                second=placed(fallback.second)
                scene=hidden ? full : fallback.scene.offsetBy(dx:safe.minX,dy:0)
            }
            return
        }
        let dx=floor(max(0,w-full.width)/2)
        let dy=floor(max(0,h-full.height)/2)
        let maxCount=CGFloat(max(1,max(counts.0,counts.1)))
        let colWidth=min(ideal,max(minimum,dx))
        let rowHeight=min(76,max(48,dy))
        let insideSides=box.insetBy(dx:colWidth,dy:0)
        let insideBands=box.insetBy(dx:0,dy:rowHeight)
        let canUseSides=(dx>=minimum || w>=2*colWidth+60) && h>=48
        let canUseBands=(dy>=48 || h>=2*rowHeight+36) && w>=48

        // Prefer the natural letterbox. Otherwise compare the visible image
        // in both arrangements, favouring a menu with every action in reach.
        let collapsed = !canUseBands && !canUseSides
        let column=max(44,min(w-4,minimum,max(48,floor(w*0.38))))
        let band=max(44,min(h-4,48))
        let oneSide=CGRect(x:0,y:0,width:max(0,w-column),height:h)
        let oneBand=CGRect(x:0,y:0,width:w,height:max(0,h-band))
        let vertical:Bool
        if collapsed {
            vertical=CanvasSpec.fit(original,into:oneSide).width > CanvasSpec.fit(original,into:oneBand).width
        } else if !canUseBands { vertical=canUseSides }
        else if !canUseSides { vertical=false }
        else if dx>=minimum { vertical=true }
        else if dy>=48 { vertical=false }
        else {
            let columns=CanvasSpec.fit(original,into:insideSides)
            let rows=CanvasSpec.fit(original,into:insideBands)
            let a=columns.width*columns.height * min(1,h/(48*maxCount))
            let b=rows.width*rows.height * min(1,w/(minimum*maxCount))
            vertical=a>=b
        }
        let slotThickness=vertical ? (collapsed ? column : colWidth) : (collapsed ? band : rowHeight)
        func rail(_ count:Int, atEnd:Bool) -> Rail {
            let n=CGFloat(max(count,1))
            if vertical {
                let cell=CGSize(width:max(44,slotThickness-4),height:min(70,max(44,floor(h/n)-4)))
                let frame=CGRect(x:atEnd || collapsed ? w-slotThickness : 0,y:0,width:slotThickness,height:h)
                return Rail(slot:frame,cell:cell,vertical:true,count:count)
            }
            let cell=CGSize(width:max(44,min(w-4,210,max(minimum-4,floor(w/n)-4))),height:max(44,slotThickness-4))
            let frame=CGRect(x:0,y:atEnd || collapsed ? h-slotThickness : 0,width:w,height:slotThickness)
            return Rail(slot:frame,cell:cell,vertical:false,count:count)
        }
        first=rail(collapsed ? counts.0+counts.1 : counts.0,atEnd:false)
        second=collapsed ? Rail(slot:.zero,cell:first.cell,vertical:false,count:0) : rail(counts.1,atEnd:true)
        if hidden { scene=full }
        else if collapsed {
            scene=CanvasSpec.fit(original,into:vertical ? oneSide : oneBand)
        } else {
            scene=CanvasSpec.fit(original,into:vertical ? insideSides : insideBands)
        }
    }
}
