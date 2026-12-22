import AppKit
import CoreGraphics
import ImageIO

/// Package the approved frog artwork at every macOS icon resolution. Preserve its generated alpha.
@main struct IconBuilder {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let sourceURL = URL(fileURLWithPath: CommandLine.arguments[2])
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw NSError(domain: "IconBuilder", code: 1) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sizes = [("icon_16x16",16), ("icon_16x16@2x",32), ("icon_32x32",32), ("icon_32x32@2x",64),
                     ("icon_128x128",128), ("icon_128x128@2x",256), ("icon_256x256",256), ("icon_256x256@2x",512),
                     ("icon_512x512",512), ("icon_512x512@2x",1024)]
        for (name, pixels) in sizes {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                          bytesPerRow: pixels * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw NSError(domain: "IconBuilder", code: 2) }
            // Keep the macOS tile silhouette smooth and remove generation fringes outside its glass rim.
            let scale = CGFloat(pixels) / 1024
            context.addPath(CGPath(roundedRect: CGRect(x: 92 * scale, y: 88 * scale, width: 828 * scale, height: 832 * scale),
                                   cornerWidth: 186 * scale, cornerHeight: 186 * scale, transform: nil))
            context.clip()
            context.interpolationQuality = .high
            context.draw(artwork, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name + ".png") as CFURL, "public.png" as CFString, 1, nil)
            else { throw NSError(domain: "IconBuilder", code: 3) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "IconBuilder", code: 4) }
        }
    }
}
