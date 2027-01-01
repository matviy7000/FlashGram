// Draws the iPhone's square icon as a Mac icon: rounded, with the margin of Apple's icon grid (824 of 1024 points).
//     swift FlashGramMacIcon.swift <source.png> <result.png> <pixels>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 4, let pixels = Int(arguments[3]), pixels > 0,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    FileHandle.standardError.write(Data("cannot draw the icon\n".utf8))
    exit(1)
}
let side = CGFloat(pixels)
let frame = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 100 / 1024, dy: side * 100 / 1024)
context.interpolationQuality = .high
context.addPath(CGPath(roundedRect: frame, cornerWidth: frame.width * 0.2237, cornerHeight: frame.width * 0.2237, transform: nil))
context.clip()
context.draw(image, in: frame)
guard let result = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, result, nil)
exit(CGImageDestinationFinalize(destination) ? 0 : 1)
