import CoreGraphics
import Foundation
// 用法：vision-check 圖片...   列出找到幾隻狗，以及圖片兩兩距離。
let r = ImageTools.pixelRect(CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), in: CGSize(width: 100, height: 200))
print(r == CGRect(x: 0, y: 0, width: 50, height: 100) ? "PASS" : "FAIL", "座標轉換", r)
let images = CommandLine.arguments.dropFirst().compactMap { path -> (String, CGImage)? in
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let i = ImageTools.decode(d) else { print("FAIL 無法解碼", path); return nil }
    return ((path as NSString).lastPathComponent, i)
}
let prints = try images.map { try PhotoMatcher.featurePrint($0.1) }
for (i, item) in images.enumerated() {
    let jpeg = ImageTools.decode(ImageTools.jpeg(item.1)!)!
    let row = try prints.map { String(format: "%.2f", try PhotoMatcher.distance(prints[i], $0)) }
    let same = try PhotoMatcher.distance(prints[i], PhotoMatcher.featurePrint(jpeg))
    print(item.0, "狗:", try PhotoMatcher.dogCrops(item.1).count, "距離:", row, "重存後:", String(format: "%.2f", same))
}
