import CoreGraphics
import Foundation

/// Vision can skip a coloured bullet while keeping the rest of the line.
/// Require both a nearby bulleted neighbour and an isolated round mark in
/// the left margin. Never infer a bullet from indentation or wording alone.
enum OCRBulletRecovery {
    static func restore(in lines: inout [RecognizedLine], image: CGImage) {
        var anchors = lines.filter { !$0.vertical && $0.text.hasPrefix("•") }
        guard !anchors.isEmpty else { return }
        let width = Double(image.width), height = Double(image.height)
        for i in lines.indices where !lines[i].vertical {
            let line = lines[i], em = line.height * height
            guard em >= 6, line.text.count >= 3, !ReadingBlock.isListRow(line.text),
                  anchors.contains(where: { anchor in
                      let gap = abs(line.y - anchor.y) / line.height
                      let indent = (line.x - anchor.x) * width / em
                      return (0.8...6).contains(gap) && (0.62...1.55).contains(anchor.height / line.height)
                          && (-0.3...2.4).contains(indent)
                  }) else { continue }
            let x = line.x * width
            let midY = (1 - line.y - line.height / 2) * height
            if let left = dotLeft(image, x: x, y: midY, em: em) {
                lines[i].text = "• " + line.text
                // The words stay where they are; only the line grows.
                lines[i].textBox = line.textBox ?? line.box
                let newX = max(0, left / width)
                lines[i].width += line.x - newX
                lines[i].x = newX
                anchors.append(lines[i])
            }
        }
    }

    private static func dotLeft(_ image: CGImage, x: Double, y: Double, em: Double) -> Double? {
        let area = CGRect(x: x - 2.1 * em, y: y - em * 0.64, width: 1.96 * em, height: em * 1.28)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard area.width > em, let patch = image.cropping(to: area) else { return nil }
        let w = 48, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(patch, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let background = (0..<3).map { channel in
            Int(stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }.sorted()[w * h / 2])
        }
        var ink = (0..<(w * h)).map { index in
            (0..<3).contains { abs(Int(pixels[4 * index + $0]) - background[$0]) > 48 }
        }
        for start in ink.indices where ink[start] {
            ink[start] = false
            var stack = [start], minX = w, maxX = 0, minY = h, maxY = 0, count = 0
            while let p = stack.popLast() {
                let col = p % w, row = p / w
                minX = min(minX, col); maxX = max(maxX, col)
                minY = min(minY, row); maxY = max(maxY, row); count += 1
                for next in [p - 1, p + 1, p - w, p + w] where ink.indices.contains(next) && abs(next % w - col) <= 1 && ink[next] {
                    ink[next] = false; stack.append(next)
                }
            }
            let dx = maxX - minX + 1, dy = maxY - minY + 1
            if minX > 0, maxX < w - 1, minY > 0, maxY < h - 1, (5...19).contains(dy),
               abs((minY + maxY) / 2 - h / 2) <= 6,
               (0.68...1.48).contains(Double(dx) / Double(dy)), Double(count) / Double(dx * dy) > 0.55 {
                return area.minX + Double(minX) * area.width / Double(w)
            }
        }
        return nil
    }
}
