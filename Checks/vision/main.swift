import AVFoundation
import CoreGraphics
import Foundation
// Usage: vision-check files...   Lists how many dogs were found and the distance between each pair of images.
// For videos (.mov, .mp4), lists the size of each sampled frame and how many dogs it has.
let r = ImageTools.pixelRect(CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), in: CGSize(width: 100, height: 200))
print(r == CGRect(x: 0, y: 0, width: 50, height: 100) ? "PASS" : "FAIL", "coordinate conversion", r)
let paths = CommandLine.arguments.dropFirst()
let isVideo = { (path: String) in ["mov", "mp4"].contains((path as NSString).pathExtension.lowercased()) }
for path in paths.filter(isVideo) {
    let frames = await VideoTools.frames(of: AVURLAsset(url: URL(fileURLWithPath: path)))
    print(frames.count == VideoTools.frameCount ? "PASS" : "FAIL", (path as NSString).lastPathComponent, "frames:",
          try frames.map { "\($0.width)x\($0.height) dogs: \(try PhotoMatcher.dogCrops($0).count)" })
}
let images = paths.filter { !isVideo($0) }.compactMap { path -> (String, CGImage)? in
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let i = ImageTools.decode(d) else { print("FAIL cannot decode", path); return nil }
    return ((path as NSString).lastPathComponent, i)
}
let prints = try images.map { try PhotoMatcher.featurePrint($0.1) }
for (i, item) in images.enumerated() {
    let jpeg = ImageTools.decode(ImageTools.jpeg(item.1)!)!
    let row = try prints.map { String(format: "%.2f", try PhotoMatcher.distance(prints[i], $0)) }
    let same = try PhotoMatcher.distance(prints[i], PhotoMatcher.featurePrint(jpeg))
    print(item.0, "dogs:", try PhotoMatcher.dogCrops(item.1).count, "distances:", row, "after re-encoding:", String(format: "%.2f", same))
}
