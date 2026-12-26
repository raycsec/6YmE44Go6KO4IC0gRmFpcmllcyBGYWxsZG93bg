import Foundation

/// Rectangles are expressed in the same safe-window coordinate space. A
/// decorative meter may briefly enter the picture, never buttons or captions.
struct VolumeMeterBounds: Equatable {
    let rect: CGRect
    let vertical: Bool
    let overPicture: Bool

    static func fit(in window: CGRect, picture: CGRect, reserved: [CGRect]) -> Self? {
        let screen = window.insetBy(dx: 6, dy: 6)
        guard window.width >= 134, window.height >= 74,
              window.width.isFinite, window.height.isFinite else { return nil }
        let occupied = reserved.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
        let image = (picture.isEmpty ? screen : picture).intersection(screen)
        func candidate(_ box: CGRect, vertical: Bool, overlay: Bool = false) -> Self? {
            guard screen.contains(box), overlay || !box.intersects(image),
                  !occupied.contains(where: { $0.intersects(box) }) else { return nil }
            return Self(rect: box, vertical: vertical, overPicture: overlay)
        }

        let length = min(184, max(120, floor(screen.width * 0.22)))
        // Stay near the image on an ultrawide window, even with very large margins.
        let above = min(max(screen.minY, image.minY - 36), screen.maxY - 28)
        let below = max(min(screen.maxY - 28, image.maxY + 8), screen.minY)
        for y in [above, below] {
            let slot = CGRect(x: screen.midX-length/2, y: y, width: length, height: 28)
            if let result = candidate(slot, vertical: false) { return result }
        }

        let rail = min(128, max(82, floor(screen.height * 0.26)))
        let left = min(max(screen.minX, image.minX - 38), screen.maxX - 26)
        let right = max(min(screen.maxX - 26, image.maxX + 12), screen.minX)
        for x in [right, left, screen.maxX - 26, screen.minX] {
            for y in [screen.midY-rail/2, screen.minY, screen.maxY-rail] {
                if let result = candidate(CGRect(x:x,y:y,width:26,height:rail),vertical:true) {
                    return result
                }
            }
        }

        // Only use the upper part of an unobstructed image. The lower part
        // carries dialogue in the optional in-picture reading mode.
        let width = min(image.width-16, length)
        guard width >= 96, image.height >= 90 else { return nil }
        for y in [image.minY+8, image.minY+46] {
            for x in [image.midX-width/2, image.maxX-width-8, image.minX+8] {
                let slot = CGRect(x:x,y:y,width:width,height:26)
                guard image.contains(slot), slot.maxY <= image.midY else { continue }
                if let result = candidate(slot,vertical:false,overlay:true) { return result }
            }
        }
        return nil
    }
}
