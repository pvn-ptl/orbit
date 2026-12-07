// Turns a screen recording into a looping GIF for the README, with no tools beyond macOS:
//   swift scripts/make-gif.swift in.mov out.gif [width=960] [fps=12] [start=0] [end=duration]
// Frames that don't change are merged into one longer frame, so pauses cost nothing.
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: make-gif in.mov out.gif [width] [fps] [start] [end]"); exit(1) }
let width = a.count > 3 ? Double(a[3])! : 960, fps = a.count > 4 ? Double(a[4])! : 12
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let duration = CMTimeGetSeconds(asset.duration)
let start = a.count > 5 ? Double(a[5])! : 0, end = a.count > 6 ? min(Double(a[6])!, duration) : duration

let gen = AVAssetImageGenerator(asset: asset)
gen.requestedTimeToleranceBefore = .zero
gen.requestedTimeToleranceAfter = .zero
gen.appliesPreferredTrackTransform = true

func scaled(_ img: CGImage) -> CGImage {
    let w = Int(width), h = Int((Double(img.height) * width / Double(img.width)).rounded())
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()!
}
func bytes(_ img: CGImage) -> Data { img.dataProvider!.data! as Data }

var frames: [(CGImage, Double)] = []
var t = start
while t < end - 0.001 {
    let img = scaled(try gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil))
    if let last = frames.last, bytes(last.0) == bytes(img) { frames[frames.count - 1].1 += 1 / fps }
    else { frames.append((img, 1 / fps)) }
    t += 1 / fps
}
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, UTType.gif.identifier as CFString, frames.count, nil)!
CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
for (img, delay) in frames {
    CGImageDestinationAddImage(out, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay,
                                                                          kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
}
guard CGImageDestinationFinalize(out) else { print("could not write \(a[2])"); exit(1) }
let size = (try? FileManager.default.attributesOfItem(atPath: a[2])[.size] as? Int) ?? 0
print("wrote \(a[2]): \(frames.count) frames, \(String(format: "%.1f", end - start)) s, \(size / 1024) KB")
