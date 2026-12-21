import Foundation

/// Self-contained full reader. Model and OCR output are escaped as text, never executed.
enum TranslationDocument {
    /// - Parameter footer: a quiet last line, such as how long each step took (2.2).
    static func html(_ result: TranslationResult, settings: AppSettings = AppSettings(), image: SourceImagePresentation? = nil,
                     footer: String? = nil, readerID: UUID? = nil, inPlace: Bool = false,
                     readingFirst: Bool = false, compareImage: Bool = false) -> Data {
        let readerLink = readerID.map { id in
            let base = "screenreader-translate://reader/\(id.uuidString)"
            let targets = settings.enabledLanguages.filter { $0 != result.resolvedTarget }.map { language in
                let url = "\(base)?target=\(language.languageCode)&amp;go=1"
                return "<a href=\"\(url)\">译成\(escaped(language.title))</a>"
            }.joined()
            return """
            <div class="language" lang="zh-Hans"><input type="checkbox" id="toggle-lang" aria-label="切换语言">
            <label for="toggle-lang">切换语言 <span aria-hidden="true">▾</span></label>
            <div class="choices"><span>\(inPlace ? "在本页重译，仅本次生效" : "点选后打开读屏重译，仅本次生效")</span>\(targets)<a href="\(base)">指定原文和译文语言</a></div></div>
            """
        } ?? ""
        let reader = settings.reader
        let japanese = JapaneseFurigana.isJapanese(target: result.target)
        // The action button gives no preview: a target changed by 语言优先级 is explained here.
        let targetNote = result.targetNote.map { "<div class=\"target-note\">\(escaped($0))</div>" } ?? ""
        let warning = result.warning.map { "<p class=\"reader-warning\"><strong>提示</strong>　\(escaped($0))</p>" } ?? ""
        // Include readings even when initially hidden so the standalone reader can toggle without a network request.
        func rendered(_ text: String) -> String {
            guard japanese else { return escaped(text) }
            let source = text as NSString
            var output = "", cursor = 0
            for annotation in JapaneseFurigana.annotations(for: text) {
                output += escaped(source.substring(with: NSRange(location: cursor, length: annotation.range.location - cursor)))
                output += "<ruby>\(escaped(source.substring(with: annotation.range)))<rt aria-hidden=\"true\">\(escaped(annotation.reading))</rt></ruby>"
                cursor = NSMaxRange(annotation.range)
            }
            return output + escaped(source.substring(from: cursor))
        }
        // 对照原文 (1.5.2): each piece's source is on the page right above its
        // translation, hidden until the page's 对照原文 button is pressed (a CSS
        // checkbox: Quick Look runs no scripts). 默认对照原文 in the settings
        // only decides whether the button starts pressed; it is off by default.
        let startsPaired = reader.showOriginal
        let sourceLang = result.detectedSource?.languageCode ?? "und"
        let visual = result.imageMode == .visual || result.mode == .visual
        let blocks = result.blocks ?? ReadingBlock.plainText(result.translated)
        var content = ""
        var originalSection = ""
        var hasSource = false
        // Keep Quick Look and exported markup independent of the local script.
        func anchor(_ id: Int) -> String {
            inPlace ? " data-block-id=\"b\(id)\"" : ""
        }
        func alert(_ block: ReadingBlock) -> String {
            block.checkAmount == true ? "<small class=\"amount-check\">请核对本行金额</small>" : ""
        }
        func source(_ text: String?) -> String {
            guard let text else { return "" }
            hasSource = true
            return "<div class=\"src\" lang=\"\(sourceLang)\">\(escaped(text))</div>"
        }
        func translation(_ block: ReadingBlock) -> String {
            if block.kind == .field, let parts = block.fieldParts {
                return "<div class=\"field-row\"><span class=\"field-label\">\(rendered(parts.label))</span><span class=\"field-value\">\(rendered(parts.value))</span></div>"
            }
            return "<div class=\"tr\">\(rendered(block.text))</div>"
        }
        func paragraph(_ pair: OriginalPairing.Pair) -> String {
            let lines = inPlace ? OriginalPairing.lines(in: pair) : [pair]
            return lines.map {
                source($0.original) + "<div class=\"tr\">" + rendered($0.translation) + "</div>"
            }.joined()
        }
        func table(_ rows: [ReadingBlock]) -> String {
            let columns = rows.compactMap { $0.tableCells?.count }.max() ?? 0
            let minimum = columns > 3 ? " style=\"min-width:\(columns * 112)px\"" : ""
            func alignment(_ value: String) -> String {
                inPlace && ReadingBlock.numericCell(value) ? " class=\"numeric\"" : ""
            }
            var html = "<div class=\"table-scroll\" role=\"region\" aria-label=\"表格，可左右滑动\" tabindex=\"0\"><table\(minimum)><tbody>"
            for block in rows {
                let tag = block.kind == .tableHeader ? "th" : "td"
                if OriginalPairing.original(of: block) != nil, let original = block.original {
                    hasSource = true
                    html += "<tr class=\"src\" lang=\"\(sourceLang)\">" + original.components(separatedBy: "\t").map { "<td\(alignment($0))>\(escaped($0.trimmingCharacters(in: .whitespaces)))</td>" }.joined() + "</tr>"
                }
                html += "<tr\(anchor(block.id))>" + (block.tableCells ?? [block.text]).enumerated().map { index, value in
                    let check = index == 0 ? alert(block) : ""
                    return "<\(tag)\(alignment(value))\(tag == "th" ? " scope=\"col\"" : "")>\(check)\(rendered(value))</\(tag)>"
                }.joined() + "</tr>"
            }
            return html + "</tbody></table></div>"
        }
        if !visual, let layout = ScreenLayout.make(blocks) {
            // Compact reading layout: one size from one left edge; pieces on
            // one row of the screen share a line, aligned rows form a grid.
            for (index, row) in layout.rows.enumerated() {
                let space = index == 0 ? "" : Self.spaceClass(row.spaceBefore)
                func cell(_ block: ReadingBlock, wide: Bool = false) -> String {
                    let original = OriginalPairing.original(of: block)
                    let text = block.fieldParts == nil && inPlace
                        ? paragraph(.init(original: original, translation: block.text))
                        : source(original) + translation(block)
                    return "<div class=\"cell\(wide ? " wide" : "")\"\(anchor(block.id))>\(alert(block))\(text)</div>"
                }
                switch row.kind {
                case .table:
                    content += "<div class=\"row-table\(space)\">\(table(row.blocks))</div>"
                case .grid(let columns):
                    content += "<div class=\"grid\(space)\" style=\"grid-template-columns:repeat(\(columns),minmax(0,1fr))\">"
                        + row.blocks.map { cell($0) }.joined() + "</div>"
                case .line:
                    // A lone label and value keep the value at the right edge.
                    let wide = row.blocks.count == 1 && row.blocks[0].fieldParts != nil
                    content += "<div class=\"row\(space)\">" + row.blocks.map { cell($0, wide: wide) }.joined() + "</div>"
                }
            }
        } else if result.blocks == nil, !visual, let paired = OriginalPairing.paragraphs(original: result.original, translated: result.translated) {
            for (index, pair) in paired.enumerated() {
                content += "<div class=\"flow\"\(anchor(index + 1))>\(paragraph(pair))</div>"
            }
        } else {
            var tableRows: [ReadingBlock] = []
            var inList = false
            for block in blocks {
                let isTable = block.kind == .tableHeader || block.kind == .tableRow
                if !isTable, !tableRows.isEmpty { content += table(tableRows); tableRows = [] }
                if block.kind == .listItem && !inList { content += "<ul>"; inList = true }
                if block.kind != .listItem && inList { content += "</ul>"; inList = false }
                if inPlace, !visual, result.blocks != nil, block.kind == .paragraph {
                    let pair = OriginalPairing.Pair(original: OriginalPairing.original(of: block), translation: block.text)
                    content += "<div class=\"flow\"\(anchor(block.id))>\(alert(block))\(paragraph(pair))</div>"
                    continue
                }
                let original = result.blocks == nil ? "" : source(OriginalPairing.original(of: block))
                let wrap = inPlace && !isTable && block.kind != .listItem
                if wrap { content += "<div\(anchor(block.id))>\(alert(block))" }
                switch block.kind {
                case .heading: content += "\(original)<h1>\(rendered(block.text))</h1>"
                case .listItem: content += "<li\(anchor(block.id))\(block.hasVisibleListMarker ? " class=\"numbered\"" : "")>\(alert(block))\(original)\(rendered(block.listText))</li>"
                case .field:
                    if let parts = block.fieldParts {
                        content += "\(original)<div class=\"field-row\"><span class=\"field-label\">\(rendered(parts.label))</span><span class=\"field-value\">\(rendered(parts.value))</span></div>"
                    } else { content += "\(original)<p class=\"field\">\(rendered(block.text))</p>" }
                case .paragraph: content += "\(original)<p>\(rendered(block.text))</p>"
                case .tableHeader, .tableRow: tableRows.append(block)
                }
                if wrap { content += "</div>" }
            }
            if inList { content += "</ul>" }
            if !tableRows.isEmpty { content += table(tableRows) }
            // No pairing is known (vision mode, or paragraphs that do not line
            // up): the source follows the text as one section.
            let hasOriginal = !result.original.isEmpty && (!visual || result.visualOCR == true)
            let blocksCarrySource = result.blocks?.contains { $0.original != nil } == true
            if hasOriginal, visual || !blocksCarrySource {
                originalSection = "<section class=\"original\"><h2 lang=\"zh-Hans\">原文</h2><p lang=\"\(sourceLang)\">\(escaped(result.original))</p></section>"
                hasSource = true
            }
        }
        let colorScheme: String
        switch settings.appearance { case .system: colorScheme = "light dark"; case .light: colorScheme = "light"; case .dark: colorScheme = "dark" }
        let base = settings.accentTheme == .custom ? settings.customAccent : settings.accentTheme.color
        func rgb(_ color: ThemeRGB) -> String {
            let c = color.normalized
            return "rgb(\(Int((c.red * 255).rounded())),\(Int((c.green * 255).rounded())),\(Int((c.blue * 255).rounded())))"
        }
        let light = ":root { --paper:#fff; --ink:#1c1c1e; --muted:#636366; --line:#e5e5ea; --tint:#f2f2f7; --accent:\(rgb(base.accessible(on: .hex(0xFFFFFF)))); }"
        let dark = ":root { --paper:#1c1c1e; --ink:#f2f2f7; --muted:#aeaeb2; --line:#38383a; --tint:#2c2c2e; --accent:\(rgb(base.accessible(on: .hex(0x1C1C1E)))); }"
        let appearance = settings.appearance == .dark ? dark : light + (settings.appearance == .system ? "@media (prefers-color-scheme:dark) { \(dark) }" : "")
        let language = result.resolvedTarget?.languageCode ?? "und"
        let rubyControl = japanese
            ? "<input type=\"checkbox\" id=\"show-furigana\"\(reader.showJapaneseFurigana ? " checked" : "")><label for=\"show-furigana\" lang=\"zh-Hans\">日语注音</label>" : ""
        // Sits right before <main> (after 原图直译's controls) so the CSS can
        // reach the sources and hide the button while the image is shown.
        let originalControl = hasSource
            ? "<input type=\"checkbox\" id=\"show-original\"\(startsPaired ? " checked" : "")><label for=\"show-original\" class=\"original-toggle\" lang=\"zh-Hans\">对照原文</label>" : ""
        let screenClass = !visual && ScreenLayout.make(blocks) != nil ? " class=\"screen\"" : ""
        // The reader's spacing preset still widens or tightens the gaps.
        let spacingScale = min(1.8, max(0.5, reader.paragraphSpacing / 14))
        let imageContent = image.map {
            ImageTranslationDocument.fragment(result, image: $0, readingFirst: readingFirst,
                                              compareImage: compareImage, rendered: rendered)
        } ?? ""
        let closeHint = inPlace ? "" : "<span class=\"close-hint\">关闭键在窗口顶部；看不到时，轻点一下页面空白处。</span>"
        let document = """
        <!doctype html><html lang="\(language)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="\(colorScheme)">
        <title>读屏</title>
        <style>\(WebFonts.faces(japanese: language == "ja"))
        :root { color-scheme:\(colorScheme); }
        body { margin:0; padding:14px max(18px, env(safe-area-inset-right)) max(24px, env(safe-area-inset-bottom)) max(18px, env(safe-area-inset-left)); background:var(--paper); color:var(--ink); -webkit-text-size-adjust:100%; font:\(reader.fontSize)px/\(reader.htmlLineHeight) \(reader.font.cssFamily); font-weight:\(reader.emphasized ? 500 : 400); line-break:strict; word-break:normal; }
        .reader { max-width:680px; margin:auto; }
        .reader-header { display:flex; flex-wrap:wrap; justify-content:space-between; column-gap:8px; padding-bottom:8px; margin-bottom:12px; border-bottom:1px solid var(--line); font:500 13px/1.45 \(WebFonts.system); color:var(--muted); }
        .language { margin-top:8px; flex-basis:100%; position:relative; }
        .language input { position:absolute; width:1px; height:1px; opacity:0; }
        .language :is(label,a) { display:inline-flex; align-items:center; gap:6px; min-height:44px; padding:0 14px; border-radius:22px; color:var(--accent); background:var(--tint); text-decoration:none; cursor:pointer; font-size:15px; }
        .language input:focus-visible + label { outline:2px solid var(--accent); }
        .choices { display:none; padding:10px 0 4px; gap:8px; flex-wrap:wrap; }
        .choices span { flex-basis:100%; }
        #toggle-lang:checked ~ .choices { display:flex; }
        #toggle-lang:checked + label span { transform:rotate(180deg); }
        .reader-header strong { color:var(--ink); font-weight:600; }
        .reader-header .close-hint { flex-basis:100%; font-weight:400; font-size:12px; }
        .target-note { margin:-4px 0 12px; font:400 13px/1.5 \(WebFonts.system); color:var(--muted); }
        .reader-warning { padding:8px 12px; margin:0 0 12px; border-inline-start:3px solid var(--accent); background:var(--tint); color:var(--ink); font:400 14px/1.5 \(WebFonts.systemShort); white-space:pre-wrap; }
        main { margin:0; }
        .amount-check { display:block; font-size:13px; color:var(--accent); }
        h1,p,li { white-space:pre-wrap; overflow-wrap:anywhere; margin:0 0 \(reader.paragraphSpacing)px; }
        h1 { font-size:\(reader.fontSize + 3)px; font-weight:600; }
        h1:not(:first-child) { margin-top:20px; } .original + h1 { margin-top:0; }
        ul { padding-left:1.2em; margin:0; }
        li.numbered { list-style:none; margin-left:-1.2em; }
        .field { font-variant-numeric:tabular-nums; padding:4px 0; }
        .field-row { display:flex; flex-wrap:wrap; align-items:baseline; column-gap:16px; row-gap:4px; margin:0 0 \(reader.paragraphSpacing)px; }
        .field-label { flex:1 1 40%; min-width:0; overflow-wrap:anywhere; }
        .field-value { margin-left:auto; max-width:100%; white-space:pre-wrap; overflow-wrap:anywhere; text-align:right; font-weight:500; font-variant-numeric:tabular-nums; }
        table { border-collapse:collapse; width:100%; table-layout:fixed; margin:0 0 \(reader.paragraphSpacing)px; font-variant-numeric:tabular-nums; }
        .table-scroll { max-width:100%; overflow-x:auto; -webkit-overflow-scrolling:touch; }
        td,th { padding:9px 8px; vertical-align:top; white-space:pre-wrap; overflow-wrap:anywhere; text-align:left; border-bottom:1px solid rgba(128,128,128,0.2); }
        td:first-child,th:first-child { padding-left:0; } td:last-child,th:last-child { padding-right:0; text-align:right; }
        td.numeric,th.numeric { text-align:right; }
        th { font-weight:600; font-size:0.9em; }
        .screen { line-height:\(Self.number(max(1.25, reader.htmlLineHeight - 0.15))); }
        .row { display:flex; flex-wrap:wrap; column-gap:1.15em; align-items:flex-start; }
        .row > .cell { flex:0 0 auto; max-width:100%; }
        .row > .cell.wide { flex:1 1 100%; }
        .grid { display:grid; column-gap:0.9em; align-items:start; }
        .cell { min-width:0; white-space:pre-wrap; overflow-wrap:anywhere; }
        .cell .field-row { margin:0; column-gap:0.6em; }
        main.screen > .s1 { margin-top:\(Self.number(0.5 * spacingScale))em; }
        main.screen > .s2 { margin-top:\(Self.number(0.95 * spacingScale))em; }
        .src { color:var(--muted); font-size:0.82em; line-height:1.35; white-space:pre-wrap; overflow-wrap:anywhere; margin-bottom:1px; }
        .flow { margin:0 0 \(reader.paragraphSpacing)px; white-space:pre-wrap; overflow-wrap:anywhere; }
        .src + h1, .src + p, .src + .field-row { margin-top:0; }
        tr.src td { color:var(--muted); font-size:0.82em; padding-bottom:0; border-bottom:none; }
        .original { margin-top:20px; padding-top:8px; border-top:1px solid var(--line); color:var(--muted); }
        .original h2 { margin:0; font-size:0.8em; font-weight:600; }
        .original p { margin-top:6px; font-size:0.9em; }
        ruby { display:inline; ruby-position:over; ruby-align:center; }
        rt { display:none; font-size:0.5em; font-weight:400; -webkit-user-select:none; user-select:none; }
        #show-furigana:checked ~ main ruby { display:revert; }
        #show-furigana:checked ~ main rt { display:revert; }
        #show-furigana, #show-original { position:absolute; width:1px; height:1px; opacity:0; }
        #show-furigana:checked + label, #show-original:checked + label { color:var(--accent); border-color:var(--accent); }
        #show-furigana:focus-visible + label, #show-original:focus-visible + label { outline:2px solid var(--accent); outline-offset:3px; }
        label[for="show-furigana"], label[for="show-original"] { display:inline-flex; align-items:center; min-height:44px; box-sizing:border-box; margin:0 8px 18px 0; padding:0 16px; border:1px solid var(--line); border-radius:22px; background:var(--tint); color:var(--muted); font:500 14px/1.5 \(WebFonts.system); cursor:pointer; }
        .reader-footer { margin:28px 0 0; padding-top:10px; border-top:1px solid var(--line); color:var(--muted); font:400 12px/1.5 \(WebFonts.systemShort); font-variant-numeric:tabular-nums; }
        main .src, main tr.src, .original { display:none; }
        #show-original:checked ~ main .src, #show-original:checked ~ .original { display:block; }
        #show-original:checked ~ main tr.src { display:table-row; }
        \(Self.entrance)
        \(appearance)
        \(imageContent.isEmpty ? "" : ImageTranslationDocument.css)
        </style></head><body><div class="reader"><header class="reader-header" lang="zh-Hans"><strong>读屏 · 译文</strong><span>\(escaped(result.sourceLanguages)) → \(escaped(result.target))</span>\(closeHint)\(readerLink)</header><div lang="zh-Hans">\(targetNote)\(warning)</div>\(rubyControl)\(imageContent)\(originalControl)<main\(screenClass)>\(content)</main>\(originalSection)\(footer.map { "<p class=\"reader-footer\" lang=\"zh-Hans\">\(escaped($0))</p>" } ?? "")</div></body></html>
        """
        return Data(document.utf8)
    }

    /// 2.3: the translation fades in line after line when the window opens,
    /// instead of appearing all at once. Opacity only, so nothing moves and
    /// the page measures the same; nothing at all with Reduce Motion.
    static let entrance: String = {
        let delays = (2...16).map { "main > :nth-child(\($0)) { animation-delay:\(($0 - 1) * 28)ms; }" }.joined(separator: " ")
        return """
        main > *, .reader-header, .target-note, .reader-warning { animation:reader-in .4s ease-out both; }
        \(delays)
        main > :nth-child(n+17) { animation-delay:450ms; }
        @keyframes reader-in { from { opacity:0; } to { opacity:1; } }
        @media (prefers-reduced-motion: reduce), print { main > *, .reader-header, .target-note, .reader-warning { animation:none; } }
        """
    }()

    /// The class for the space above a row of the compact layout.
    /// A page that says why nothing was translated, for the 读屏全文 window:
    /// a language that is off or not supported is a notice, not an error.
    static func notice(_ message: String, settings: AppSettings = AppSettings()) -> Data {
        let scheme = settings.appearance == .dark ? "dark" : (settings.appearance == .light ? "light" : "light dark")
        let html = """
        <!doctype html><html lang="zh-Hans"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="\(scheme)"><title>读屏</title>
        <style>\(WebFonts.faces(japanese: false))
        body { font: -apple-system-body; \(WebFonts.isNeeded ? "font-family: \(WebFonts.system); " : "")margin: 0; padding: 32px 24px; line-height: 1.6; }
        h1 { font-size: 1.2em; margin: 0 0 12px; }
        body { background:Canvas; color:CanvasText; }
        p { margin: 0 0 10px; }
        </style></head><body>
        <h1>读屏没有翻译这张截图</h1>
        <p>\(escaped(message))</p>
        </body></html>
        """
        return Data(html.utf8)
    }

    static func spaceClass(_ spacing: ScreenLayout.Spacing) -> String {
        switch spacing { case .tight: return ""; case .small: return " s1"; case .section: return " s2" }
    }

    /// CSS number without float noise ("0.3", not "0.30000000000000004").
    static func number(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
