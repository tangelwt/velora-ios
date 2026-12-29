// Run on the Mac host. Ignore the status bar and home indicator when
// distinguishing a rendered view from an otherwise blank launch frame.
import Foundation
import ImageIO
import CoreGraphics

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let context = CGContext(data: nil, width: 80, height: 160, bitsPerComponent: 8,
                              bytesPerRow: 80, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let data = context.data else { exit(2) }
context.interpolationQuality = .high
context.draw(image, in: CGRect(x: 0, y: 0, width: 80, height: 160))
let bytes = data.assumingMemoryBound(to: UInt8.self)
let center = UnsafeBufferPointer(start: bytes + 80 * 18, count: 80 * 124)
guard let low = center.min(), let high = center.max(), Int(high) - Int(low) >= 24 else { exit(1) }
