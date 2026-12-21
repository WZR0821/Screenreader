import CoreText
import Foundation
import ImageIO
import UIKit

/// CSS-only controls work in Quick Look without scripts, network access or a
/// live connection to the app. Every source / translation string is escaped.
enum ImageTranslationDocument {
    static func fragment(_ result: TranslationResult, image: SourceImagePresentation,
                         readingFirst: Bool = false, compareImage: Bool = false,
                         rendered: (String) -> String) -> String {
        let items = ImageTranslationLayout.items(in: result)
        guard !items.isEmpty else { return "" }
        // The app's own layout on a 360-point canvas, written as shares of the
        // canvas width so it scales with the Quick Look page.
        let width = 360.0, height = 360 * Double(image.height) / Double(image.width)
        let pixels = ImageOverlayPalette.Pixels(data: image.data)
        // 2.3: the same scene as the app: source text lifted off the picture,
        // translations on the rebuilt background, room to run on into.
        let scene = ImageOverlayScene.prepare(pixels: pixels, items: items)
        let japanese = JapaneseFurigana.isJapanese(target: result.target)
        func number(_ value: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value) }
        func cqw(_ value: CGFloat) -> String { number(Double(value) / width * 100) + "cqw" }
        func css(_ color: ThemeRGB) -> String {
            let value = color.normalized
            return "rgb(\(Int((value.red * 255).rounded())),\(Int((value.green * 255).rounded())),\(Int((value.blue * 255).rounded())))"
        }
        var overflowLinks: [String] = []
        let erased = scene.patch != nil
        let canvas = CGSize(width: width, height: height)
        let measured = items.indices.map { index in
            ImageTranslationLayout.placement(of: items[index], in: canvas, room: index < scene.rooms.count ? scene.rooms[index] : .none)
        }
        func annotations(_ item: ImageTranslationLayout.Item) -> [JapaneseFurigana.Annotation] {
            japanese ? JapaneseFurigana.annotations(for: item.text) : []
        }
        let ownBold = items.indices.map { index in index < scene.bold.count ? scene.bold[index] : items[index].heading }
        // Lines set alike keep one size and, down a list, one left edge, as in the app.
        let kinds = items.indices.map { index -> ImageOverlayTypography.Kind? in
            let item = items[index], placement = measured[index]
            guard !item.vertical, !(index < scene.unchanged.count && scene.unchanged[index]) else { return nil }
            let natural = ImageOverlayTypography.fitted(item: item, placement: placement.local, color: .black,
                                                        annotations: annotations(item), bold: ownBold[index])
            return .init(line: placement.line, size: natural.fontSize, heading: item.heading,
                         background: index < scene.surfaces.count ? scene.surfaces[index]?.background : nil, bold: ownBold[index],
                         left: placement.text.minX, leading: placement.alignment == .leading)
        }
        let shared = ImageOverlayTypography.harmonized(kinds)
        let edges = ImageOverlayTypography.sharedLeftEdges(kinds, tolerance: max(2, width * 0.012))
        let overlays = items.enumerated().map { index, item -> String in
            // Numbers and names the translation copies keep the picture's own
            // pixels; a clear label still opens them for review.
            if index < scene.unchanged.count, scene.unchanged[index] {
                let tile = measured[index].tile
                return """
                <label class="overlay-word overlay-kept" for="image-review-\(item.id)" aria-label="\(TranslationDocument.escaped(item.text))" style="left:\(cqw(tile.minX));top:\(cqw(tile.minY));width:\(cqw(tile.width));height:\(cqw(tile.height))"></label>
                """
            }
            let bold = ownBold[index]
            let surface = index < scene.surfaces.count ? scene.surfaces[index] : nil
            let placement = edges[index].map { measured[index].starting(at: $0, in: canvas) } ?? measured[index]
            let fit = ImageOverlayTypography.fitted(item: item, placement: placement.local, color: .black,
                annotations: annotations(item), bold: bold, preferredSize: shared[index])
            let colors: String
            if let surface, erased, surface.lifted {
                // Straight onto the rebuilt background; a soft halo on a photo.
                colors = ";background:transparent;color:\(css(surface.ink))"
                    + (surface.busy ? ";text-shadow:0 0 0.28em \(css(surface.background)),0 0 0.28em \(css(surface.background))" : "")
            } else {
                colors = pixels.flatMap { ImageOverlayPalette.sample($0, box: item.box, line: item.lineHeight, vertical: item.vertical) }
                    .map { ";background:\(css($0.background));color:\(css($0.ink))" } ?? ""
            }
            let align: String
            switch placement.alignment { case .leading: align = "left"; case .center: align = "center"; case .trailing: align = "right" }
            let tile = placement.tile, text = fit.rect
            let words: String
            if let lineHeight = fit.lineHeight {
                // WebKit rounds line-height down to whole pixels, so a paragraph
                // it wraps itself creeps upward line by line. Each of the app's
                // own lines gets its own position instead.
                let source = fit.text as NSString
                words = (CTFrameGetLines(fit.frame) as! [CTLine]).enumerated().map { index, line in
                    let range = CTLineGetStringRange(line)
                    let part = source.substring(with: NSRange(location: range.location, length: range.length))
                        .replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                    return "<span class=\"overlay-line\" style=\"top:\(cqw(CGFloat(index) * lineHeight));height:\(cqw(lineHeight))\">\(rendered(part))</span>"
                }.joined()
            } else {
                words = rendered(item.text)
            }
            if fit.truncated {
                overflowLinks.append("""
                <label for="image-review-\(item.id)"><span>\(TranslationDocument.escaped(item.original))</span><span aria-hidden="true">›</span></label>
                """)
            }
            return """
            <label class="overlay-word" for="image-review-\(item.id)" style="--i:\(min(index, 20));left:\(cqw(tile.minX));top:\(cqw(tile.minY));width:\(cqw(tile.width));height:\(cqw(tile.height));font-size:\(cqw(fit.fontSize))\(colors)"><span class="overlay-text\(item.vertical ? " vertical-word" : "")" style="left:\(cqw(text.minX));top:\(cqw(text.minY));width:\(cqw(text.width));height:\(cqw(text.height));font-size:\(cqw(fit.fontSize));line-height:\(fit.lineHeight.map(cqw) ?? "normal");text-align:\(align);font-weight:\(bold ? 600 : 400)">\(words)</span>\(fit.truncated ? "<span class=overflow-mark aria-hidden=true>•••</span>" : "")</label>
            """
        }.joined()
        let overflowList = overflowLinks.isEmpty ? "" : """
        <div class="image-overflow-list"><strong lang="zh-Hans">展开完整译文</strong>\(overflowLinks.joined())</div>
        """
        let details = items.map { item in
            """
            <input type="radio" class="presentation-input image-review-choice" name="image-review" id="image-review-\(item.id)">
            <section class="image-detail" role="dialog" aria-label="核对译文">
            <div class="image-detail-card"><header lang="zh-Hans"><strong>核对译文</strong><label for="image-review-closed">关闭核对</label></header>
            <h2 lang="zh-Hans">完整译文</h2><p>\(rendered(item.text))</p><h2 lang="zh-Hans">原文</h2><p lang="\(result.detectedSource?.languageCode ?? "und")">\(TranslationDocument.escaped(item.original))</p></div></section>
            """
        }.joined()
        return """
        <input class="presentation-input" type="radio" name="presentation" id="presentation-image"\(readingFirst ? "" : " checked")>
        <input class="presentation-input" type="radio" name="presentation" id="presentation-reading"\(readingFirst ? " checked" : "")>
        <div class="presentation-control" lang="zh-Hans" role="group" aria-label="译文显示方式"><label for="presentation-image">原图直译</label><label for="presentation-reading">阅读</label></div>
        <section class="image-pane"><input class="presentation-input" type="checkbox" id="image-original"\(compareImage ? " checked" : "")>
        <div class="image-actions" lang="zh-Hans"><span>\(overflowLinks.isEmpty ? "点按译文核对" : "点按省略号展开译文") · 可双指缩放</span><label for="image-original">原图对照</label></div>
        <div class="image-canvas" style="aspect-ratio:\(image.width)/\(image.height)">
        <img alt="原始截图" width="\(image.width)" height="\(image.height)" src="data:image/jpeg;base64,\(image.data.base64EncodedString())">\(patchTag(scene))
        <div class="image-overlay">\(overlays)</div></div>
        \(overflowList)
        <div class="image-review-controls"><input type="radio" class="presentation-input" name="image-review" id="image-review-closed" checked>\(details)</div>
        </section>
        """
    }

    /// The lifted source text as a transparent PNG over the screenshot.
    private static func patchTag(_ scene: ImageOverlayScene) -> String {
        guard let patch = scene.patch else { return "" }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return "" }
        CGImageDestinationAddImage(destination, patch, nil)
        guard CGImageDestinationFinalize(destination) else { return "" }
        return "<img class=\"image-patch\" alt=\"\" aria-hidden=\"true\" src=\"data:image/png;base64,\((data as Data).base64EncodedString())\">"
    }

    static let css = """
    .presentation-input { position:absolute; width:1px; height:1px; opacity:0; }
    .presentation-control { display:flex; padding:3px; border-radius:10px; background:var(--tint); margin-bottom:8px; font:500 14px/1.3 \(WebFonts.systemShort); }
    .presentation-control label { flex:1; text-align:center; padding:12px 6px; cursor:pointer; border-radius:8px; }
    #presentation-image:checked ~ .presentation-control label[for="presentation-image"], #presentation-reading:checked ~ .presentation-control label[for="presentation-reading"] { background:var(--paper); box-shadow:0 1px 3px #0002; }
    .presentation-input:focus-visible ~ .presentation-control { outline:2px solid var(--accent); }
    #presentation-image:checked ~ main, #presentation-image:checked ~ .original, #presentation-image:checked ~ .original-toggle { display:none; }
    #presentation-reading:checked ~ .image-pane { display:none; }
    .image-actions { display:flex; justify-content:space-between; gap:8px; align-items:center; font:12px/1.5 \(WebFonts.systemShort); color:var(--muted); }
    .image-actions label { display:inline-flex; min-height:44px; align-items:center; padding:0 8px; cursor:pointer; }
    #image-original:checked ~ .image-actions label { color:var(--accent); font-weight:600; }
    .image-canvas { container-type:inline-size; position:relative; width:100%; overflow:hidden; border-radius:10px; background:var(--tint); }
    .image-canvas img { display:block; width:100%; height:auto; }
    .image-canvas img.image-patch { position:absolute; inset:0; width:100%; height:100%; }
    .image-overlay { position:absolute; inset:0; width:100%; height:100%; }
    #image-original:checked ~ .image-canvas .image-overlay, #image-original:checked ~ .image-canvas .image-patch, #image-original:checked ~ .image-overflow-list, #image-original:checked ~ .image-review-controls { display:none; }
    .image-patch { animation:patch-in .3s ease-out both; }
    .overlay-word { animation:overlay-in .35s ease-out both; animation-delay:calc(var(--i, 0) * 18ms); }
    @keyframes patch-in { from { opacity:0; } to { opacity:1; } }
    @keyframes overlay-in { from { opacity:0; } to { opacity:1; } }
    @media (prefers-reduced-motion: reduce), print { .image-patch, .overlay-word { animation:none; } }
    .overlay-word { display:block; position:absolute; box-sizing:border-box; overflow:hidden; background:var(--paper); color:var(--ink); border-radius:2px; cursor:pointer; font-family:\(WebFonts.systemShort); }
    .overlay-word.overlay-kept { background:transparent; }
    .overlay-text { display:block; position:absolute; margin:0; padding:0; white-space:pre-wrap; overflow-wrap:anywhere; }
    .overlay-line { display:block; position:absolute; left:0; right:0; white-space:pre; }
    .vertical-word { writing-mode:vertical-rl; text-orientation:mixed; }
    .overflow-mark { position:absolute; bottom:0; right:0; display:grid; place-items:center; width:22px; height:14px; max-width:100%; max-height:100%; overflow:hidden; border-radius:4px; background:#244a80; color:white; font:700 9px/1 \(WebFonts.systemShort); }
    .image-overflow-list { margin-top:12px; font:500 16px/1.4 \(WebFonts.systemShort); }
    .image-overflow-list label { display:flex; gap:8px; align-items:center; justify-content:space-between; min-height:44px; cursor:pointer; color:var(--accent); }
    .image-overflow-list label span:first-child { overflow:hidden; white-space:nowrap; text-overflow:ellipsis; }
    .image-detail { display:none; position:fixed; inset:0; background:#0005; z-index:10; padding:24px 16px; align-items:center; justify-content:center; }
    .image-review-choice:checked + .image-detail { display:flex; }
    .image-detail-card { box-sizing:border-box; width:100%; max-width:560px; max-height:85vh; overflow:auto; background:var(--paper); border-radius:22px; padding:20px; font-size:18px; }
    .image-detail header { position:sticky; top:0; background:var(--paper); display:flex; justify-content:space-between; align-items:center; gap:12px; }
    .image-detail header label { display:inline-flex; align-items:center; min-height:44px; color:var(--accent); cursor:pointer; }
    .image-detail h2 { font-size:13px; color:var(--muted); font-weight:500; margin:16px 0 8px; }
    #show-furigana:checked ~ .image-pane ruby { display:revert; }
    #show-furigana:checked ~ .image-pane rt { display:revert; }
    """
}
