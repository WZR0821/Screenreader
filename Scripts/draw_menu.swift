// Regenerate with swift Scripts/draw_menu.swift from the repository root.
// Optional --ocr writes the raw Vision page to stdout for screens-v1.
import AppKit
import Vision

let name = "drawn-menu-ja.png"
let destination = URL(fileURLWithPath: "Tests/Fixtures").appendingPathComponent(name)
let height: CGFloat = 2774
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: Int(height),
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                              isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = context

func color(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(deviceRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
let ink = color(0x302439), plum = color(0x723452), grey = color(0x706D76)
let jade = color(0x09685E), mint = color(0xD8F2E8), paper = color(0xFFFDF8)
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ fill: NSColor, _ radius: CGFloat = 0) {
    fill.setFill()
    NSBezierPath(roundedRect: NSRect(x: x, y: height-y-h, width: w, height: h),
                 xRadius: radius, yRadius: radius).fill()
}
func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ fill: NSColor) {
    fill.setFill()
    NSBezierPath(ovalIn: NSRect(x: x-r, y: height-y-r, width: 2*r, height: 2*r)).fill()
}
enum Anchor { case left, center, right }
func label(_ text: String, _ x: CGFloat, _ centerY: CGFloat, _ size: CGFloat, _ fill: NSColor = ink,
           bold: Bool = false, anchor: Anchor = .left) {
    let font = NSFont(name: bold ? "HiraginoSans-W6" : "HiraginoSans-W3", size: size)!
    let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fill]
    let bounds = (text as NSString).size(withAttributes: style)
    let start = x - (anchor == .left ? 0 : anchor == .right ? bounds.width : bounds.width / 2)
    precondition(start >= 0 && start + bounds.width <= 1280, text)
    (text as NSString).draw(at: NSPoint(x: start, y: height-centerY-bounds.height/2), withAttributes: style)
}

// A fictional shop's geometric sunrise, partly visible through the navigation strip.
rect(0, 0, 1280, height, paper)
rect(0, 0, 1280, 290, color(0xF3D9C9))
dot(863, 203, 164, color(0xF59E68))
dot(1124, 372, 207, plum)
dot(524, 468, 294, jade)
rect(0, 0, 1280, 207, color(0xFFFEF4, alpha: 0.78))
rect(0, 282, 1280, height-282, paper, 42)
rect(0, 345, 1280, height-345, paper)
label("18:42", 76, 49, 42, bold: true)
for i in 0..<4 { rect(965+CGFloat(i)*15, 56-CGFloat(i)*7, 10, 10+CGFloat(i)*7, ink, 3) }
label("5G", 1042, 50, 35, bold: true)
rect(1122, 31, 84, 40, ink, 10)
rect(1209, 43, 5, 16, ink, 2)
rect(1127, 36, 74, 30, paper, 5)
rect(1131, 40, 58, 22, ink, 3)
let back = NSBezierPath()
back.move(to: NSPoint(x: 92, y: height-121))
back.line(to: NSPoint(x: 67, y: height-147))
back.line(to: NSPoint(x: 92, y: height-173))
back.lineWidth = 8
back.lineCapStyle = .round
back.lineJoinStyle = .round
ink.setStroke()
back.stroke()
label("月舟キッチン", 187, 146, 47, bold: true)

label("炭火焼きチキンと彩り野菜の", 64, 358, 72, bold: true)
label("玄米弁当 / Garden Rice Box", 64, 446, 72, bold: true)
rect(64, 534, 1152, 3, color(0xCBBEC8))
let notes = [
    "香味だれには、白ごま、ねぎ、生姜を使っています。",
    "玄米に赤米を混ぜました。",
    "炭火でじっくり焼いた鶏肉に、季節の野菜を添えた",
    "お弁当です。野菜は仕入れにより変わります。",
    "ごまを抜く場合は、たれを付けずにお届けします。"
]
for (i, note) in notes.enumerated() { label(note, 64, 620+CGFloat(i)*55, 41, grey) }
rect(58, 903, 1164, 237, mint, 29)
label("夕暮れのお弁当割引", 99, 957, 45, jade, bold: true)
label("本日のお会計で対象のお弁当を二つ注文すると、", 99, 1027, 41, jade)
label("追加のお茶を一杯無料でお楽しみいただけます。", 99, 1086, 41, jade)

// Three distinct price rows. Only the two previous amounts are struck through.
label("価格", 64, 1317, 50)
label("特別価格 1,350円", 1212, 1230, 55, plum, bold: true, anchor: .right)
label("通常料金 1,580円", 1212, 1317, 46, grey, anchor: .right)
label("1,860円", 1212, 1398, 46, grey, anchor: .right)
for y: CGFloat in [1317, 1398] { rect(1030, y, 184, 2, grey) }
rect(64, 1471, 1152, 2, color(0xE3DDD7))
label("数量", 64, 1571, 50)
for x: CGFloat in [845, 1160] {
    dot(x, 1571, 55, mint)
    rect(x-22, 1567, 44, 8, jade, 4)
}
rect(1156, 1549, 8, 44, jade, 4)
label("2", 1002, 1571, 55, bold: true, anchor: .center)
rect(0, 1674, 1280, 19, color(0xF3EEE9))

label("お飲み物 / Drinks", 64, 1801, 56, bold: true)
rect(974, 1752, 242, 94, color(0xF8E2E8), 18)
label("選択必須", 1095, 1801, 42, plum, bold: true, anchor: .center)
label("一つお選びください", 64, 1894, 40, grey)
let drinks = ["レモン茶 / Lemon Tea", "りんごソーダ / Apple Soda", "冷たい紅茶 / Iced Tea", "桃のジュース / Peach Juice"]
for (i, drink) in drinks.enumerated() {
    let y = CGFloat(2026+i*145)
    dot(103, y, 29, i == 0 ? jade : color(0xA9A6AF))
    dot(103, y, 24, paper)
    if i == 0 { dot(103, y, 16, jade) }
    label(drink, 192, y, 50)
    if i < drinks.count-1 { rect(192, y+72, 1018, 2, color(0xE9E5E2)) }
}
rect(52, 2570, 1176, 152, jade, 40)
label("注文内容を確認する", 640, 2646, 54, .white, bold: true, anchor: .center)

try bitmap.representation(using: .png, properties: [:])!.write(to: destination, options: .atomic)
if CommandLine.arguments.contains("--ocr") {
    let request = VNRecognizeTextRequest()
    request.recognitionLanguages = ["ja-JP", "en-US"]
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(url: destination).perform([request])
    let lines = (request.results ?? []).compactMap { observation -> [String: Any]? in
        guard let best = observation.topCandidates(1).first else { return nil }
        let frame = observation.boundingBox
        let dx = (observation.topRight.x - observation.topLeft.x) * 1280
        let dy = (observation.topRight.y - observation.topLeft.y) * height
        return ["text": best.string, "confidence": best.confidence, "slope": dx > 0 ? dy / dx : 0,
                "x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
    }
    let page: [String: Any] = ["image": name, "width": 1280, "height": Int(height), "lines": lines]
    let data = try JSONSerialization.data(withJSONObject: page, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
}
