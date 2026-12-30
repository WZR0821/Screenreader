import CoreText
import UIKit

/// Self-contained full reader. Model and OCR output are escaped as text, never executed.
enum TranslationDocument {
    /// - Parameter footer: a quiet last line, such as how long each step took (2.2).
    static func html(_ result: TranslationResult, settings: AppSettings = AppSettings(), image: SourceImagePresentation? = nil,
                     footer: String? = nil, readerID: UUID? = nil, inPlace: Bool = false,
                     readingFirst: Bool = false, compareImage: Bool = false) -> Data {
        let languages = "\(escaped(result.sourceLanguages)) → \(escaped(result.target))"
        let readerLink = readerID.map { id in
            let base = "screenreader-translate://reader/\(id.uuidString)"
            let targets = settings.enabledLanguages.filter { $0 != result.resolvedTarget }.map { language in
                let url = "\(base)?target=\(language.languageCode)&amp;go=1"
                return "<a href=\"\(url)\">译成\(escaped(language.title))</a>"
            }.joined()
            return """
            <div class="language" lang="zh-Hans"><input type="checkbox" id="toggle-lang" aria-label="切换语言">
            <label for="toggle-lang">\(inPlace ? languages : "切换语言") <span aria-hidden="true">▾</span></label>
            <div class="choices"><span>\(inPlace ? "在本页重译，仅本次生效" : "点选后打开读屏重译，仅本次生效")</span>\(targets)<a href="\(base)">指定原文和译文语言</a></div></div>
            """
        } ?? ""
        let recoveryLink = result.incomplete && !inPlace ? readerID.map {
            "<p class=\"reader-warning\"><a href=\"screenreader-translate://reader/\($0.uuidString)\">在读屏中继续翻译</a></p>"
        } ?? "" : ""
        let reader = settings.reader
        let japanese = JapaneseFurigana.isJapanese(target: result.target)
        // 3.0.0 (52): routine remarks (a changed target, unclear characters) are not
        // on the page: its first line already names both languages.
        let notices = result.cardNotices
        let targetNote = notices.note.map { "<div class=\"target-note\">\(escaped($0))</div>" } ?? ""
        let warning = notices.inline.map { "<p class=\"reader-warning\"><strong>提示</strong>　\(escaped($0))</p>" } ?? ""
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
            block.checkAmount == true ? Self.amountSign : ""
        }
        /// The sign goes right behind the amount.
        func checked(_ text: String, _ check: Bool) -> String {
            guard check else { return rendered(text) }
            let at = OCRCurrencyReview.markPosition(in: text)
            return rendered(String(text[..<at])) + Self.amountSign + rendered(String(text[at...]))
        }
        func source(_ text: String?) -> String {
            guard let text else { return "" }
            hasSource = true
            return "<div class=\"src\" lang=\"\(sourceLang)\">\(escaped(text))</div>"
        }
        func paragraph(_ pair: OriginalPairing.Pair, check: Bool = false) -> String {
            let lines = inPlace ? OriginalPairing.lines(in: pair) : [pair]
            return lines.enumerated().map { index, line in
                source(line.original) + "<div class=\"tr\">" + checked(line.translation, check && index == lines.count - 1) + "</div>"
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
                    let check = index == (block.tableCells?.count ?? 1) - 1 ? alert(block) : ""
                    return "<\(tag)\(alignment(value))\(tag == "th" ? " scope=\"col\"" : "")>\(rendered(value))\(check)</\(tag)>"
                }.joined() + "</tr>"
            }
            return html + "</tbody></table></div>"
        }
        if !visual, let layout = ScreenLayout.make(blocks) {
            // The screen's own arrangement, one grid for each row. Showing the
            // source changes the widths, so every row has both sets.
            let plain = Self.pageRows(layout, reader: reader, paired: false), open = Self.pageRows(layout, reader: reader, paired: true)
            for (row, pairedRow) in zip(plain, open) {
                func columns(_ row: ScreenFlow.PageRow) -> String {
                    guard !row.columns.isEmpty, let last = row.items.last, layout.pieces[last].hasTimelineInset else {
                        return row.columns.map { Self.number($0) + "%" }.joined(separator: " ")
                    }
                    // On a narrow page the date still needs its measured width.
                    // Let only the status (or its aligned note) give up space.
                    let left = row.columns.dropLast().map { share in
                        "max(\(Self.number(share))%, \(Self.number(share * Self.pageWidth / 100))px)"
                    }
                    return (left + ["minmax(0, 1fr)"]).joined(separator: " ")
                }
                let style = "--m:\(Self.number(row.above))em;--n:\(Self.number(pairedRow.above))em"
                    + (row.columns.isEmpty ? "" : ";--c:\(columns(row))") + (pairedRow.columns.isEmpty ? "" : ";--d:\(columns(pairedRow))")
                let kind = "row" + (row.columns.isEmpty ? " loose" : "") + (pairedRow.columns.isEmpty ? " loose-open" : "") + (row.ruled ? " ruled" : "")
                content += "<div class=\"\(kind)\" style=\"\(style)\">"
                func cell(_ index: Int, column: String) -> String {
                    let piece = layout.pieces[index]
                    let edge = piece.place.edge == .left ? "l" : piece.place.edge == .right ? "e" : "c"
                    let tlClass = piece.timeline.map { " tl tl-\($0)" } ?? (piece.isTimelineNote ? " tl-note" : "")
                    let name = "cell \(edge)"
                        + (piece.isBubble ? " bubble" : "")
                        + (piece.isPill ? " pill" : "")
                        + (piece.isBold ? " bold" : "")
                        + (piece.isPrice ? " price" : "")
                        + (piece.isMonospaced && !piece.isPrice ? " mono" : "")
                        + (piece.isAccent ? " accent" : "")
                        + (piece.place.quiet ? " quiet" : "")
                        + tlClass
                    let innerHTML: String
                    if let list = piece.pairedListParts(paired: true) {
                        let markClass = piece.isStepNumber ? "list-mark step-mark" : "list-mark"
                        let srcHTML = piece.showsOriginal(paired: true) ? source(list.originalBody) : ""
                        innerHTML = "<div class=\"list-wrap\"><span class=\"\(markClass)\">\(escaped(list.marker))</span><div class=\"list-col\">\(srcHTML)<div class=\"tr\">\(checked(list.translatedBody, piece.checksAmount))</div></div></div>"
                    } else {
                        let srcHTML = piece.showsOriginal(paired: true) ? source(piece.original) : ""
                        innerHTML = srcHTML + "<div class=\"tr\">\(checked(piece.text, piece.checksAmount))</div>"
                    }
                    return "<div class=\"\(name)\"\(column)\(piece.leads ? anchor(piece.block.id) : "")>"
                        + innerHTML + "</div>"
                }
                for (position, index) in row.items.enumerated() {
                    let column = " style=\"grid-column:\(position * 2 + 2)\""
                    if let time = layout.stackedClocks[index] {
                        // Both labels stay in the left grid cell even when
                        // showing the source changes the height on the right.
                        content += "<div class=\"stamp\"\(column)>" + cell(index, column: "")
                            + cell(time, column: "") + "</div>"
                    } else {
                        content += cell(index, column: column)
                    }
                }
                content += "</div>"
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
                    content += "<div class=\"flow\"\(anchor(block.id))>\(paragraph(pair, check: block.checkAmount == true))</div>"
                    continue
                }
                let original = result.blocks == nil ? "" : source(OriginalPairing.original(of: block))
                let wrap = inPlace && !isTable && block.kind != .listItem
                if wrap { content += "<div\(anchor(block.id))>" }
                let check = block.checkAmount == true
                switch block.kind {
                case .heading: content += "\(original)<h1>\(checked(block.text, check))</h1>"
                case .listItem: content += "<li\(anchor(block.id))\(block.hasVisibleListMarker ? " class=\"numbered\"" : "")>\(original)\(checked(block.listText, check))</li>"
                case .field:
                    if let parts = block.fieldParts {
                        content += "\(original)<div class=\"field-row\"><span class=\"field-label\">\(rendered(parts.label))</span><span class=\"field-value\">\(checked(parts.value, check))</span></div>"
                    } else { content += "\(original)<p class=\"field\">\(checked(block.text, check))</p>" }
                case .paragraph: content += "\(original)<p>\(checked(block.text, check))</p>"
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
        let light = ":root { --paper:#fff; --ink:#1c1c1e; --muted:#636366; --line:#e5e5ea; --tint:#f2f2f7; --check:#c93400; --accent:\(rgb(base.accessible(on: .hex(0xFFFFFF)))); }"
        let dark = ":root { --paper:#1c1c1e; --ink:#f2f2f7; --muted:#aeaeb2; --line:#38383a; --tint:#2c2c2e; --check:#ff9f0a; --accent:\(rgb(base.accessible(on: .hex(0x1C1C1E)))); }"
        let appearance = settings.appearance == .dark ? dark : light + (settings.appearance == .system ? "@media (prefers-color-scheme:dark) { \(dark) }" : "")
        let language = result.resolvedTarget?.languageCode ?? "und"
        let rubyControl = japanese
            ? "<input type=\"checkbox\" id=\"show-furigana\"\(reader.showJapaneseFurigana ? " checked" : "")><label for=\"show-furigana\" lang=\"zh-Hans\">日语注音</label>" : ""
        // Each checkbox sits right before its label in the first row; the CSS
        // reaches the text from the page's root with :has().
        let originalControl = hasSource
            ? "<input type=\"checkbox\" id=\"show-original\"\(startsPaired ? " checked" : "")><label for=\"show-original\" class=\"original-toggle\" lang=\"zh-Hans\">对照原文</label>" : ""
        let screenClass = !visual && ScreenLayout.make(blocks) != nil ? " class=\"screen\"" : ""
        let imageContent = image.map {
            ImageTranslationDocument.fragment(result, image: $0, readingFirst: readingFirst,
                                              compareImage: compareImage, rendered: rendered)
        } ?? ""
        // The app's own window has a title and a close button, and its language
        // button names both languages; Quick Look's page says so itself.
        let title = inPlace && readerID != nil ? "" : "<strong>读屏 · 译文</strong><span>\(languages)</span>"
        let closeHint = inPlace ? "" : "<span class=\"close-hint\">关闭键在窗口顶部；看不到时，轻点一下页面空白处。</span>"
        let tools = readerLink.isEmpty && !hasSource && !japanese ? ""
            : "<div class=\"tools\">\(readerLink)\(originalControl)\(rubyControl)</div>"
        let header = title.isEmpty && closeHint.isEmpty && tools.isEmpty ? ""
            : "<header class=\"reader-header\" lang=\"zh-Hans\">\(title)\(closeHint)\(tools)</header>"
        let document = """
        <!doctype html><html lang="\(language)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="\(colorScheme)">
        <title>读屏</title>
        <style>\(WebFonts.faces(japanese: language == "ja"))
        :root { color-scheme:\(colorScheme); }
        body { margin:0; padding:14px max(18px, env(safe-area-inset-right)) max(24px, env(safe-area-inset-bottom)) max(18px, env(safe-area-inset-left)); background:var(--paper); color:var(--ink); -webkit-text-size-adjust:100%; font:\(reader.fontSize)px/\(reader.htmlLineHeight) \(reader.font.cssFamily); font-weight:\(reader.emphasized ? 500 : 400); line-break:strict; word-break:normal; }
        .reader { max-width:680px; margin:auto; }
        .reader-header { display:flex; flex-wrap:wrap; justify-content:space-between; column-gap:8px; margin-bottom:12px; font:500 13px/1.45 \(WebFonts.system); color:var(--muted); }
        .tools { flex-basis:100%; position:relative; display:flex; flex-wrap:wrap; gap:8px; padding:4px 0; }
        .language { display:contents; }
        /* Each switch lies on the left edge of its own label (the margin cancels its width and the gap), above the label's tap area: VoiceOver works the switch itself. */
        .tools input { position:relative; z-index:1; flex:none; align-self:center; width:1px; height:1px; margin:0 -9px 0 0; opacity:0; }
        .tools :is(label,a) { position:relative; display:inline-flex; align-items:center; gap:5px; min-height:36px; box-sizing:border-box; padding:0 13px; border-radius:18px; color:var(--accent); background:var(--tint); background:color-mix(in srgb, var(--accent) 9%, transparent); text-decoration:none; cursor:pointer; font:500 14px/1.3 \(WebFonts.system); }
        .tools :is(label,a)::after { content:""; position:absolute; inset:-4px 0; }
        .tools input:focus-visible + label { outline:2px solid var(--accent); outline-offset:3px; }
        #show-furigana:checked + label, #show-original:checked + label { background:var(--accent); color:var(--paper); }
        .choices { display:none; flex-basis:100%; order:9; padding:4px 0; gap:8px; flex-wrap:wrap; }
        .choices span { flex-basis:100%; }
        #toggle-lang:checked ~ .choices { display:flex; }
        #toggle-lang:checked + label span { transform:rotate(180deg); }
        .reader-header strong { color:var(--ink); font-weight:600; }
        .reader-header .close-hint { flex-basis:100%; font-weight:400; font-size:12px; }
        .target-note { margin:-4px 0 12px; font:400 13px/1.5 \(WebFonts.system); color:var(--muted); }
        .reader-warning { padding:8px 12px; margin:0 0 12px; border-inline-start:3px solid var(--accent); background:var(--tint); color:var(--ink); font:400 14px/1.5 \(WebFonts.systemShort); white-space:pre-wrap; }
        main { margin:0; }
        .amount-check { color:var(--check); white-space:nowrap; font-size:0.85em; } .amount-check svg { width:1em; height:0.94em; vertical-align:-0.08em; }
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
        .screen { line-height:\(Self.number(max(1.25, reader.htmlLineHeight - ScreenLayout.lineHeightReduction))); }
        .row { display:grid; grid-template-columns:var(--c); margin-top:var(--m); align-items:start; }
        .row.loose { display:flex; flex-wrap:wrap; gap:0.24em 1em; }
        .stamp { min-width:0; max-width:100%; }
        .row.ruled { position:relative; } .row.ruled::before { content:""; position:absolute; left:0; right:0; top:calc(var(--m) / -2); border-top:1px solid color-mix(in srgb, var(--ink) 10%, transparent); }
        .cell { min-width:0; max-width:100%; box-sizing:border-box; white-space:pre-wrap; overflow-wrap:break-word; word-break:normal; font-variant-numeric:tabular-nums; }
        .cell.c { justify-self:center; text-align:center; } .cell.e { justify-self:end; text-align:right; }
        .cell.quiet { color:var(--muted); }
        .cell.bold .tr { font-weight:600; }
        .cell.price .tr { font-variant-numeric:tabular-nums; font-weight:600; }
        .cell.mono .tr { font-family:\(WebFonts.cjk)ui-monospace, SFMono-Regular, Menlo, monospace; }
        .cell.accent .tr { color:var(--accent); }
        .cell.pill { display:inline-flex; flex-direction:column; justify-content:center; min-height:34px; padding:6px 14px; border-radius:17px; border:1px solid color-mix(in srgb, var(--accent) 45%, transparent); }
        .cell.pill .tr { font-weight:600; }
        .cell.tl, .cell.tl-note { position:relative; padding-left:16px; }
        .cell.tl::before { content:""; position:absolute; left:2px; top:0.42em; width:6px; height:6px; border-radius:50%; background:color-mix(in srgb, var(--muted) 60%, transparent); }
        .cell.tl-current::before, .cell.tl-current-last::before { left:1.5px; width:7px; height:7px; background:var(--accent); }
        .cell.tl::after { content:""; position:absolute; left:4.25px; top:calc(0.42em + 7px); bottom:-10px; width:1.5px; background:color-mix(in srgb, var(--ink) 18%, transparent); }
        .cell.tl-last::after, .cell.tl-current-last::after { display:none; }
        .list-wrap { display:flex; align-items:flex-start; gap:0.45em; text-align:left; }
        .list-mark { flex:none; min-width:1.15em; font-variant-numeric:tabular-nums; }
        .list-mark.step-mark { color:var(--accent); font-weight:600; min-width:1.6em; }
        .list-col { flex:1; min-width:0; }
        .cell.bubble { max-width:82%; padding:0.45em 0.8em; border-radius:1.1em; text-align:left; background:var(--tint); }
        .cell.bubble.e { background:color-mix(in srgb, var(--ink) 13%, var(--paper)); }
        .reader:has(#show-original:checked) .row { display:grid; grid-template-columns:var(--d); margin-top:var(--n); align-items:start; }
        .reader:has(#show-original:checked) .row.loose-open { display:flex; flex-wrap:wrap; gap:0.5em 1em; }
        .reader:has(#show-original:checked) .row.ruled::before { top:calc(var(--n) / -2); }
        .reader:has(#show-original:checked) .cell.quiet:has(.src) { color:inherit; }
        .reader:has(#show-original:checked) .src + .tr { padding-left:8px; border-left:2px solid color-mix(in srgb, var(--accent) 35%, transparent); }
        .reader:has(#show-original:checked) .list-col .src + .tr { position:relative; padding-left:0; border-left:none; }
        .reader:has(#show-original:checked) .list-col .src + .tr::before { content:""; position:absolute; left:-5px; top:2px; bottom:2px; width:2px; border-radius:1px; background:color-mix(in srgb, var(--accent) 35%, transparent); }
        .src { color:var(--muted); font-size:0.82em; line-height:1.35; white-space:pre-wrap; overflow-wrap:break-word; word-break:normal; margin-bottom:2px; }
        .flow { margin:0 0 \(reader.paragraphSpacing)px; white-space:pre-wrap; overflow-wrap:anywhere; }
        .src + h1, .src + p, .src + .field-row { margin-top:0; }
        tr.src td { color:var(--muted); font-size:0.82em; padding-bottom:0; border-bottom:none; }
        .original { margin-top:20px; padding-top:8px; border-top:1px solid var(--line); color:var(--muted); }
        .original h2 { margin:0; font-size:0.8em; font-weight:600; }
        .original p { margin-top:6px; font-size:0.9em; }
        ruby { display:inline; ruby-position:over; ruby-align:center; }
        rt { display:none; font-size:0.5em; font-weight:400; -webkit-user-select:none; user-select:none; }
        .reader:has(#show-furigana:checked) main :is(ruby,rt) { display:revert; }
        .reader-footer { margin:28px 0 0; padding-top:10px; border-top:1px solid var(--line); color:var(--muted); font:400 12px/1.5 \(WebFonts.systemShort); font-variant-numeric:tabular-nums; }
        main .src, main tr.src, .original { display:none; }
        .reader:has(#show-original:checked) main .src, .reader:has(#show-original:checked) .original { display:block; }
        .reader:has(#show-original:checked) main tr.src { display:table-row; }
        \(Self.entrance)
        \(appearance)
        \(imageContent.isEmpty ? "" : ImageTranslationDocument.css)
        </style></head><body><div class="reader">\(header)<div lang="zh-Hans">\(targetNote)\(warning)\(recoveryLink)</div>\(imageContent)<main\(screenClass)>\(content)</main>\(originalSection)\(footer.map { "<p class=\"reader-footer\" lang=\"zh-Hans\">\(escaped($0))</p>" } ?? "")</div></body></html>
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

    /// Read out as a sentence, seen as a sign.
    static let amountSign = "<span class=\"amount-check\" role=\"img\" aria-label=\"请核对本行金额\">\u{2009}<svg viewBox=\"0 0 16 15\" aria-hidden=\"true\"><path d=\"M8 1.2 15 13.8H1Z\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linejoin=\"round\"/><path d=\"M8 5.6v4\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\"/><circle cx=\"8\" cy=\"11.7\" r=\".9\" fill=\"currentColor\"/></svg></span>"

    private static let pageWidth = 354.0

    /// The rows of a screen at a phone's width, in shares of it. Wider windows
    /// only have more room between the texts.
    static func pageRows(_ layout: ScreenLayout, reader: ReaderPreferences, paired: Bool) -> [ScreenFlow.PageRow] {
        let em = reader.fontSize, width = pageWidth
        let line = max(1.25, reader.htmlLineHeight - ScreenLayout.lineHeightReduction) * em
        let font = RubyTextLayout.font(reader, size: em), small = RubyTextLayout.font(reader, size: em * 0.82)
        // Match .cell.mono .tr. Tabular digits in the body font still have a
        // proportional space, slash and colon, unlike the exported timestamp.
        let mono = UIFont.monospacedSystemFont(ofSize: em, weight: reader.emphasized ? .medium : .regular)
        let monoBold = UIFont.monospacedSystemFont(ofSize: em, weight: .semibold)
        func translatedFont(_ piece: ScreenLayout.Piece) -> UIFont {
            guard piece.isMonospaced && !piece.isPrice else { return font }
            return piece.isBold ? monoBold : mono
        }
        func size(_ text: String, _ font: UIFont, _ width: Double) -> (width: Double, lines: Double) {
            let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            // Three in a hundred to spare: the page may measure a letter differently.
            let limit = width.isFinite ? width / 1.03 : 100_000
            let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: limit, height: 1_000_000), nil)
            return (ceil(size.width * 1.03) + 1, max(1, (size.height / font.lineHeight).rounded()))
        }
        let extraW = layout.pieces.map { piece -> Double in
            let showOrig = piece.showsOriginal(paired: paired)
            var w = piece.isBubble ? em * 1.6 : (piece.isPill ? 28.0 : 0)
            if piece.hasTimelineInset { w += 16 }
            if showOrig && piece.pairedListParts(paired: paired) == nil { w += 8 }
            return w
        }
        func text(_ piece: ScreenLayout.Piece) -> String { piece.text + (piece.checksAmount ? " ⚠︎" : "") }
        let natural = layout.pieces.indices.map { index -> Double in
            let piece = layout.pieces[index]
            let showOrig = piece.showsOriginal(paired: paired)
            let source = showOrig ? piece.original.map { size($0, small, .infinity).width } ?? 0 : 0
            return max(size(text(piece), translatedFont(piece), .infinity).width, source) + extraW[index]
        }
        let minWidths = layout.pieces.indices.map { index -> Double in
            let piece = layout.pieces[index]
            let showOrig = piece.showsOriginal(paired: paired)
            let trBody = piece.listParts?.body ?? piece.text
            var wordW = ScreenLayout.longestEnglishWord(in: trBody).map { size($0, translatedFont(piece), .infinity).width } ?? 0
            if showOrig, let orig = piece.original {
                let srcBody = piece.pairedListParts(paired: true)?.originalBody ?? orig
                if let w = ScreenLayout.longestEnglishWord(in: srcBody) {
                    wordW = max(wordW, size(w, small, .infinity).width)
                }
            }
            if wordW > 0, let list = piece.pairedListParts(paired: paired) {
                wordW += max(size(list.marker, font, .infinity).width, em * (piece.isStepNumber && list.marker.count > 2 ? 2.6 : 1.15)) + em * 0.45
            }
            return wordW > 0 ? wordW + extraW[index] : 0
        }
        // The page's lines carry their own leading, so none is added between rows.
        let spacing = layout.page.spacing(em: em, leading: 0, scale: reader.spacingScale, paired: paired)
        let flow = layout.flow(paired: paired)
        let placement = flow.place(width: width, spacing: spacing, alignsBottoms: false, natural: natural, minWidths: minWidths) { index, width in
            let piece = layout.pieces[index], inside = max(em, width - extraW[index])
            let showOrig = piece.showsOriginal(paired: paired)
            let source = showOrig ? piece.original.map { size($0, small, inside).lines * em * 0.82 * 1.35 + 2 } ?? 0 : 0
            let base = size(text(piece), translatedFont(piece), inside).lines * line + source + (piece.isBubble ? em * 0.9 : (piece.isPill ? 12 : 0))
            return piece.isPill ? max(34, base) : base
        }
        return flow.pageRows(placement, width: width, em: em)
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
