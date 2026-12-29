import Foundation

/// Rectangles are expressed in the same safe-window coordinate space. A
/// decorative meter may briefly enter the picture, never buttons or captions.
struct VolumeMeterBounds: Equatable {
    let rect: CGRect
    let vertical: Bool
    let overPicture: Bool

    /// The settings strip is an anchor below the buttons, not the buttons'
    /// own frame. Fit to the intersection *before* applying the level.
    static func track(_ anchor:CGRect,in viewport:CGRect) -> CGRect? {
        guard !anchor.isEmpty,!viewport.isEmpty else { return nil }
        let row=anchor.intersection(viewport)
        guard row.width>=58, row.height>=4 else { return nil }
        return CGRect(x:row.minX+5,y:row.midY-2,width:row.width-10,height:4)
    }

    static func fit(in window: CGRect, picture: CGRect, reserved: [CGRect]) -> Self? {
        let screen = window.insetBy(dx: 6, dy: 6)
        guard window.width >= 134, window.height >= 74,
              window.width.isFinite, window.height.isFinite else { return nil }
        let occupied = reserved.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
        let image = (picture.isEmpty ? screen : picture).intersection(screen)
        // A fitted image often has a fractional origin. Comparing edges
        // directly avoids rejecting a contained slot after intersection
        // rounds its height. No overflow tolerance is granted.
        func fits(_ box:CGRect,in scope:CGRect) -> Bool {
            !scope.isEmpty && scope.minX<=box.minX && scope.maxX>=box.maxX &&
                scope.minY<=box.minY && scope.maxY>=box.maxY
        }
        func candidate(_ box: CGRect, vertical: Bool, overlay: Bool = false) -> Self? {
            guard fits(box,in:screen), overlay || !box.intersects(image),
                  !occupied.contains(where: { $0.intersects(box) }) else { return nil }
            return Self(rect: box, vertical: vertical, overPicture: overlay)
        }

        let length = min(184, max(120, floor(screen.width * 0.22)))
        let rail = min(128, max(82, floor(screen.height * 0.26)))
        let left = min(max(screen.minX, image.minX - 38), screen.maxX - 26)
        let right = max(min(screen.maxX - 26, image.maxX + 12), screen.minX)
        let top = min(max(screen.minY,image.minY+8),screen.maxY-rail)
        let above = min(max(screen.minY, image.minY - 36), screen.maxY - 28)
        let below = max(min(screen.maxY - 28, image.maxY + 8), screen.minY)

        // Anchor at the upper leading edge of the picture on wide windows.
        // On shorter screens prefer another free band to moving a live button.
        func vertical(_ x:CGFloat,_ y:CGFloat) -> Self? {
            candidate(CGRect(x:x,y:y,width:26,height:rail),vertical:true)
        }
        func horizontal(_ x:CGFloat,_ y:CGFloat) -> Self? {
            candidate(CGRect(x:x,y:y,width:length,height:28),vertical:false)
        }
        let head = max(screen.minX,min(screen.maxX-length,image.minX + 12))
        if let slot = vertical(left,top) ?? horizontal(head,above) { return slot }
        for x in [left,screen.minX,right,screen.maxX - 26] {
            let possible = occupied.compactMap { box in
                box.minX < x+26 && box.maxX > x ? box.maxY+1 : nil
            }.sorted()
            for y in [top,screen.minY] + possible + [screen.midY-rail/2,screen.maxY-rail] {
                if let result = vertical(x,y) { return result }
            }
        }
        for y in [above,below] {
            for x in [head,screen.midX-length/2,screen.maxX-length] {
                if let result = horizontal(x,y) { return result }
            }
        }

        // Only use the upper part of an unobstructed image. The lower part
        // carries dialogue in the optional in-picture reading mode.
        let width = min(image.width-16, length)
        for y in [image.minY+8, image.minY+46] where width >= 96 && image.height >= 90 {
            for x in [image.minX+8, image.midX-width/2, image.maxX-width-8] {
                let slot = CGRect(x:x,y:y,width:width,height:26)
                guard fits(slot,in:image), slot.maxY <= image.midY else { continue }
                if let result = candidate(slot,vertical:false,overlay:true) { return result }
            }
        }
        // A narrow portrait or a short split window may fit only the
        // speaker mark and percentage, even when no full rail will fit.
        for scope in [image,screen] where scope.width >= 76 && scope.height >= 64 {
            for x in [scope.minX+4,scope.maxX-72,scope.midX-34] {
                for y in [scope.minY+4,scope.minY+32,scope.midY-26] {
                    let slot=CGRect(x:x,y:y,width:68,height:24)
                    guard fits(slot,in:scope),slot.maxY<=scope.midY else { continue }
                    if let result = candidate(slot,vertical:false,overlay:slot.intersects(image)) { return result }
                }
            }
        }
        // Last resort in a short split window. Keep the same occupied
        // rectangles and safe screen bounds for both smaller formats.
        for scope in [image,screen] {
            for x in [scope.minX+5,scope.maxX-31] {
                let slot=CGRect(x:x,y:scope.minY+5,width:26,height:60)
                if fits(slot,in:scope),
                   let result=candidate(slot,vertical:true,overlay:slot.intersects(image)) { return result }
            }
            for x in [scope.minX+5,scope.maxX-55] {
                let slot=CGRect(x:x,y:scope.minY+5,width:50,height:24)
                if fits(slot,in:scope),slot.maxY<=scope.midY,
                   let result=candidate(slot,vertical:false,overlay:slot.intersects(image)) { return result }
            }
        }
        // The generic reader reserves an entire toolbar. In a short
        // window the fixed rows above can straddle its lower edge.
        if picture==window {
            for row in occupied where row.minX<=screen.minX && row.maxX>=screen.maxX &&
                row.minY<=screen.minY && row.maxY<screen.midY {
                for x in [screen.minX+4,screen.maxX-72,screen.midX-34] {
                    for h:CGFloat in [24,20] {
                        let slot=CGRect(x:x,y:row.maxY+1,width:68,height:h)
                        if let result=candidate(slot,vertical:false,overlay:true) { return result }
                    }
                }
                let slot=CGRect(x:screen.minX,y:row.maxY+1,width:26,height:60)
                if let result=candidate(slot,vertical:true,overlay:true) { return result }
            }
        }
        return nil
    }
}
