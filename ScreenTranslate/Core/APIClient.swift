import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct APIClient {
    static let liveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    let session: URLSession
    init(session: URLSession = APIClient.liveSession) { self.session = session }

    static func endpoint(configuration: ProviderConfiguration, models: Bool = false) throws -> URL {
        let input = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: input),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw TranslationError.invalidURL
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        // Accept either an API base URL or a full endpoint without appending it twice.
        for suffix in ["/chat/completions", "/responses", "/messages", "/models"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        components.path = path + "/" + (models ? "models" : configuration.style.route)
        guard let url = components.url else { throw TranslationError.invalidURL }
        return url
    }

    typealias PartialHandler = @Sendable (String) -> Void

    /// Opens the connection to the provider while OCR runs, so the translation
    /// request does not wait for DNS, TCP and TLS. The request carries no key,
    /// header or content, and its reply is ignored. Only the live session is
    /// warmed; tests and fixtures supply their own session.
    func warmUp(configuration: ProviderConfiguration) {
        guard session === Self.liveSession, let request = Self.warmUpRequest(configuration: configuration) else { return }
        session.dataTask(with: request).resume()
    }

    static func warmUpRequest(configuration: ProviderConfiguration) -> URLRequest? {
        guard let url = try? endpoint(configuration: configuration) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        return request
    }

    /// Translates `text`. Long text without an image is split into a few
    /// concurrent requests. When `onPartial` is set the reply is streamed and
    /// `onPartial` receives readable text as it arrives; that preview is never
    /// the final result, which passes the same checks as a non-streamed reply.
    func translate(_ text: String, settings: AppSettings, apiKey: String,
                   timeout: TimeInterval = 25, imageJPEG: Data? = nil, fromImageText: Bool = false,
                   preserveBlocks: Bool = false, readingBlocks: [ReadingBlock]? = nil,
                   imageDetails: [Data] = [], onPartial: PartialHandler? = nil) async throws -> TranslationOutput {
        try Task.checkCancellation()
        guard imageDetails.isEmpty || imageJPEG != nil else { throw TranslationError.invalidImage }
        let detailBytes: Int = imageDetails.reduce(0) { total, data in total + data.count }
        let imageBytes: Int = (imageJPEG?.count ?? 0) + detailBytes
        guard imageDetails.count <= 2, imageBytes <= 8_388_608 else { throw TranslationError.imageTooLarge }
        let clean = try TextPreparation.validated(text)
        let layoutMode = preserveBlocks && imageJPEG == nil
        // Quick mode pairs screen pieces with numbered lines; professional mode
        // keeps its strict JSON protocol.
        let lineMode = layoutMode && settings.mode == .quick && readingBlocks?.isEmpty == false
        // OCR rows still need a coverage check when the user has explicitly
        // chosen the source. Never change the language sent to the provider.
        let checkChinese = imageJPEG == nil && settings.target == .simplifiedChinese &&
            (fromImageText || readingBlocks?.isEmpty == false ||
             (settings.source == .automatic && (settings.keepChineseTarget || ChineseScreen.recognizes(clean))))
        let menu = checkChinese && layoutMode && Self.hasShortActions(readingBlocks, fromImageText: fromImageText)
        let request = Request(settings: settings, apiKey: apiKey, timeout: timeout, fromImageText: fromImageText,
                              menu: menu, checkChinese: checkChinese)
        var output: TranslationOutput
        if imageJPEG == nil, clean.count > TranslationChunking.threshold,
           let chunked = try await translateInChunks(clean, layoutMode: layoutMode, lineMode: lineMode, readingBlocks: readingBlocks,
                                                     request: request, onPartial: onPartial) {
            output = chunked
        } else {
            let layout = layoutMode && !lineMode ? ProfessionalLayout(clean, readingBlocks: readingBlocks) : nil
            let lines = lineMode ? readingBlocks.map(NumberedLines.init) : nil
            output = try await translateOnce(clean, layout: layout, lines: lines, request: request,
                                             imageJPEG: imageJPEG, imageDetails: imageDetails, onPartial: onPartial)
        }
        if lineMode || menu, let blocks = output.blocks {
            let repaired = try await askingAgain(blocks, request: request, numbered: lineMode)
            let completed = lineMode ? NumberedLines.completed(repaired) : repaired
            output.blocks = completed
            output.text = completed.map(\.text).joined(separator: "\n\n")
        }
        if checkChinese, output.blocks == nil, ChineseScreen.untranslated(clean, output.text) {
            throw TranslationError.unexpectedLanguage
        }
        if checkChinese, let blocks = output.blocks {
            let checked = Self.checkedChinese(blocks)
            if checked != blocks {
                output.blocks = checked
                output.text = checked.map(\.text).joined(separator: "\n\n")
            }
            output.warning = LanguageIdentification.joined(output.warning, ChineseScreen.missingWarning(for: checked))
        }
        // Manual single-line review also uses an explicit source language.
        // Reject unsafe answers before the pipeline can cache them.
        if let blocks = output.blocks {
            if blocks.contains(where: { block in
                block.untranslated != true && block.place?.codeVerbatim != true &&
                    ScreenLabels.invalidShortAnswer(block.original ?? "", block.text)
            }) { throw TranslationError.incompleteLayout }
        } else if layoutMode, ScreenLabels.invalidShortAnswer(clean, output.text) {
            throw TranslationError.incompleteLayout
        }
        if let blocks = output.blocks {
            // Inspect the final rows, after chunk assembly and any missing-row
            // repair. A visible number warning also holds back cache and history.
            if blocks.contains(where: { $0.checkNumbers == true }) {
                output.unverifiedCoverage = true
            }
            output.warning = LanguageIdentification.joined(output.warning, ScreenFilenames.missingWarning(for: blocks),
                                                            NumberedLines.missingWarning(for: blocks),
                                                            ProfessionalLayout.numberMismatchWarning(for: blocks))
        }
        // Intentionally retained source rows do not describe the language
        // of the translation. Do not reject the warning along with them.
        let translated = output.blocks?.filter { $0.untranslated != true }.map(\.text).joined(separator: "\n") ?? output.text
        try Self.validateOutputLanguage(translated, target: settings.target, fromImage: imageJPEG != nil)
        return output
    }

    /// The parts of a translation request shared by every chunk.
    private struct Request: Sendable {
        var settings: AppSettings
        var apiKey: String
        var timeout: TimeInterval
        var fromImageText: Bool
        var menu: Bool
        var checkChinese: Bool
    }

    private static func hasShortActions(_ blocks: [ReadingBlock]?, fromImageText: Bool) -> Bool {
        guard let blocks, blocks.count >= 3,
              fromImageText || blocks.contains(where: { $0.sourceBox?.isValid == true }),
              !blocks.contains(where: { $0.place?.codeVerbatim == true || $0.tableCells != nil })
        else { return false }
        let rows = blocks.map(\.text)
        return rows.contains { ScreenLabels.shortActions[ScreenLabels.normalized($0)] != nil } &&
            ScreenLabels.isControlList(rows)
    }

    /// Repair empty numbered rows and echoed button labels together, at
    /// most once. Never resubmit a failed group or a partially translated cell.
    private func askingAgain(_ blocks: [ReadingBlock], request: Request, numbered: Bool) async throws -> [ReadingBlock] {
        let blanks = numbered ? NumberedLines.unanswered(blocks) : []
        let buttons = Set(request.menu ? blocks.indices.filter { index in
            let row = blocks[index]
            guard let original = row.original, row.untranslated != true,
                  row.place?.codeVerbatim != true, row.tableCells == nil else { return false }
            return ScreenLabels.shortActions[ScreenLabels.normalized(original)] != nil
        } : [])
        var result = blocks
        for index in buttons where ScreenLabels.invalidShortAnswer(blocks[index].original ?? "", blocks[index].text) {
            result[index].text = blocks[index].original ?? ""
        }
        let echoes = buttons.filter { index in
            ScreenLabels.normalized(result[index].text) == ScreenLabels.normalized(blocks[index].original ?? "")
        }
        let missing = echoes.union(blanks.count * 2 <= blocks.count ? blanks : []).sorted()
        guard !missing.isEmpty else { return result }
        try Task.checkCancellation()
        let sources = missing.map { index in
            var source = blocks[index]; source.text = source.original ?? ""; source.original = nil
            return source
        }
        let text = sources.map(\.text).joined(separator: "\n\n")
        var retry = request
        if !echoes.isEmpty && missing.count == echoes.count { retry.timeout = min(request.timeout, 10) }
        let answer: TranslationOutput
        do {
            answer = try await translateOnce(text, layout: numbered ? nil : ProfessionalLayout(text, readingBlocks: sources),
                                             lines: numbered ? NumberedLines(sources) : nil, request: retry,
                                             imageJPEG: nil, imageDetails: [], onPartial: nil)
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return result }
        try Task.checkCancellation()
        guard let found = answer.blocks, found.count == missing.count else { return result }
        for (index, block) in zip(missing, found) where block.untranslated != true {
            guard !block.text.allSatisfy(\.isWhitespace) else { continue }
            if buttons.contains(index) {
                guard let original = blocks[index].original, !ChineseScreen.untranslated(original, block.text),
                      !ProfessionalLayout.hasNumberMismatch(block) else { continue }
            }
            result[index].text = block.text
            result[index].untranslated = nil
            result[index].missingLine = nil
        }
        return result
    }

    /// A failed group still owns exactly the same rows. Never submit it a
    /// second time as an empty numbered response, or swallow cancellation.
    static func protectGroup(_ group: [ReadingBlock], operation: () async throws -> TranslationOutput) async throws -> TranslationOutput {
        do { return try await operation() }
        catch {
            try Task.checkCancellation()
            guard let problem = error as? TranslationError, problem.retryableResult else { throw error }
            let blocks = group.enumerated().map { offset, source -> ReadingBlock in
                var block = source
                block.id = offset + 1
                block.original = source.text
                if block.place?.codeVerbatim != true && !LocalTranslationPlan.passthrough(source.text) {
                    block.untranslated = true
                    block.missingLine = true
                }
                return block
            }
            return TranslationOutput(text: blocks.map(\.text).joined(separator: "\n\n"),
                warning: problem.recoveryMessage, blocks: blocks)
        }
    }

    /// Flag residual UI text cell by cell, preserving adjacent prices and
    /// already translated cells. Let the reader explicitly request a repair.
    static func checkedChinese(_ blocks: [ReadingBlock]) -> [ReadingBlock] {
        blocks.map { block in
            guard let original = block.original, block.place?.codeVerbatim != true,
                  block.untranslated != true else { return block }
            if ScreenLabels.invalidShortAnswer(original, block.text) {
                var rejected = block
                rejected.text = original
                rejected.untranslated = true
                rejected.untranslatedCells = [0]
                return rejected
            }
            let source = LocalImageTranslationPlan.cells(original)
            var values = LocalImageTranslationPlan.cells(block.text)
            guard values.count == source.count else {
                var incomplete = block
                incomplete.untranslated = true
                incomplete.missingLine = true
                return incomplete
            }
            let missing = values.indices.filter { ChineseScreen.untranslated(source[$0], values[$0]) }
            guard !missing.isEmpty else { return block }
            var copy = block
            var fragments: [String: String] = [:]
            for index in missing {
                let partial = ChineseScreen.retainedCell(source[index], values[index], id: index)
                values[index] = partial?.text ?? ChineseScreen.retainedText(values[index], fallback: source[index])
                if let partial { fragments.merge(partial.words) { first, _ in first } }
            }
            copy.translatedFragments = fragments.isEmpty ? nil : fragments
            copy.text = values.joined(separator: "\t")
            copy.untranslated = true
            copy.untranslatedCells = missing
            return copy
        }
    }

    /// Returns nil when the text fits in one request.
    private func translateInChunks(_ clean: String, layoutMode: Bool, lineMode: Bool = false, readingBlocks: [ReadingBlock]?,
                                   request: Request, onPartial: PartialHandler?) async throws -> TranslationOutput? {
        if lineMode, let readingBlocks {
            let groups = TranslationChunking.blockGroups(readingBlocks)
            guard groups.count > 1 else { return nil }
            let collector = onPartial.map {
                PartialTextCollector(count: groups.count, separators: Array(repeating: "\n", count: groups.count - 1), emit: $0)
            }
            let outputs = try await TranslationChunking.run(count: groups.count) { index in
                let group = groups[index]
                let partial: PartialHandler? = collector.map { collector in { @Sendable text in collector.update(index, text) } }
                return try await Self.protectGroup(group) {
                    try await self.translateOnce(group.map(\.text).joined(separator: "\n\n"), layout: nil,
                                                 lines: NumberedLines(group), request: request,
                                                 imageJPEG: nil, imageDetails: [], onPartial: partial)
                }
            }
            // Plain fallback must never erase a failed filename check in
            // another chunk. Keep those blocks and their retry positions.
            let hasMissing = outputs.contains { output in
                guard let blocks = output.blocks else { return false }
                return output.unverifiedCoverage || blocks.contains { $0.untranslated == true || $0.missingLine == true ||
                    ProfessionalLayout.hasNumberMismatch($0) }
                    || !NumberedLines.unanswered(blocks).isEmpty
            }
            if !hasMissing && outputs.contains(where: { $0.blocks == nil }) {
                return TranslationOutput(text: outputs.map { output in
                    output.blocks.map { NumberedLines.completed($0).map(\.text).joined(separator: "\n\n") } ?? output.text
                }.joined(separator: "\n\n"), warning: Self.mergedWarning(outputs),
                   unverifiedCoverage: outputs.contains(where: \.unverifiedCoverage))
            }
            var blocks: [ReadingBlock] = []
            for (group, output) in zip(groups, outputs) {
                blocks += output.blocks ?? NumberedLines(group).fallbackBlocks(output.text)
            }
            for index in blocks.indices { blocks[index].id = index + 1 }
            return TranslationOutput(text: blocks.map(\.text).joined(separator: "\n\n"),
                                     warning: Self.mergedWarning(outputs), blocks: blocks,
                                     unverifiedCoverage: outputs.contains(where: \.unverifiedCoverage))
        }
        if layoutMode {
            let groups = TranslationChunking.blockGroups(readingBlocks ?? ReadingBlock.plainText(clean))
            guard groups.count > 1 else { return nil }
            var offsets: [Int] = []
            var total = 0
            for group in groups { offsets.append(total); total += group.count }
            let collector = onPartial.map {
                PartialTextCollector(count: groups.count, separators: Array(repeating: "\n\n", count: groups.count - 1), emit: $0)
            }
            let outputs = try await TranslationChunking.run(count: groups.count) { index in
                let group = groups[index]
                let text = group.map(\.text).joined(separator: "\n\n")
                let partial: PartialHandler? = collector.map { collector in { @Sendable text in collector.update(index, text) } }
                return try await Self.protectGroup(group) {
                    try await self.translateOnce(text, layout: ProfessionalLayout(text, readingBlocks: group),
                                                 request: request, imageJPEG: nil, imageDetails: [], onPartial: partial)
                }
            }
            var blocks: [ReadingBlock] = []
            for (index, output) in outputs.enumerated() {
                // Each request numbers its blocks from 1; restore the global order.
                for var block in output.blocks ?? [] { block.id += offsets[index]; blocks.append(block) }
            }
            guard blocks.count == total else { throw TranslationError.incompleteLayout }
            return TranslationOutput(text: blocks.map(\.text).joined(separator: "\n\n"),
                                     warning: Self.mergedWarning(outputs), blocks: blocks)
        }
        let plan = TranslationChunking.textPlan(clean)
        guard plan.pieces.count > 1 else { return nil }
        let collector = onPartial.map { PartialTextCollector(count: plan.pieces.count, separators: plan.separators, emit: $0) }
        let outputs = try await TranslationChunking.run(count: plan.pieces.count) { index in
            let partial: PartialHandler? = collector.map { collector in { @Sendable text in collector.update(index, text) } }
            return try await self.translateOnce(plan.pieces[index], layout: nil, request: request,
                                                imageJPEG: nil, imageDetails: [], onPartial: partial)
        }
        var text = outputs[0].text
        for index in 1..<outputs.count { text += plan.separators[index - 1] + outputs[index].text }
        return TranslationOutput(text: text, warning: Self.mergedWarning(outputs))
    }

    private static func mergedWarning(_ outputs: [TranslationOutput]) -> String? {
        var seen: [String] = []
        for warning in outputs.compactMap(\.warning) where !seen.contains(warning) { seen.append(warning) }
        return seen.isEmpty ? nil : seen.joined(separator: "\n")
    }

    /// One HTTP request. Language validation happens once, on the merged text.
    private func translateOnce(_ clean: String, layout: ProfessionalLayout?, lines: NumberedLines? = nil, request options: Request,
                               imageJPEG: Data?, imageDetails: [Data], onPartial: PartialHandler?) async throws -> TranslationOutput {
        try Task.checkCancellation()
        let settings = options.settings
        var input = clean
        var instructions = try imageJPEG == nil ? TextPreparation.instructions(settings: settings)
            : TextPreparation.imageInstructions(settings: settings)
        if options.fromImageText && settings.mode != .quick {
            instructions += "\n输入来自本机截图 OCR。完整翻译每个块到最后一项，不删除内容块或独立数字。保持标题、说明、选项、价格和数量的所属关系；不确定或截断的文字不能靠常识补全。日英重复仍须遵守每块数字完整的约束。不要概括成摘要。"
        }
        let files = layout?.filenames ?? ScreenFilenames(blocks: lines?.source ?? [])
        if let layout {
            input = try layout.requestText(protecting: files)
            instructions += "\n" + layout.outputInstructions(fromImageText: options.fromImageText)
        } else if let lines {
            input = lines.requestText(protecting: files)
            instructions += "\n" + NumberedLines.instructions
        }
        if options.menu {
            // Only emit trusted roles and the current request's local IDs.
            let rows = layout?.blocks.map(\.text) ?? lines?.source.map(\.text) ?? []
            let roles = rows.enumerated().compactMap { index, text in
                ScreenLabels.shortActions[ScreenLabels.normalized(text)].map { "\(index + 1): \($0)" }
            }
            if !roles.isEmpty {
                instructions += "\nUI buttons by ID: " + roles.joined(separator: "; ") +
                    ". Translate each of these standalone actions into a short Simplified Chinese label in Han characters. Do not copy their English initials or add explanations."
            }
        }
        if !files.isEmpty { instructions += "\n" + ScreenFilenames.instructions }
        if files.hasMenuActions {
            instructions += "\nKeep menu labels in quotation marks. Translate every action inside each label next to its filename token, including both actions of a compound command."
        }
        if settings.imageOverlay, layout != nil || lines != nil { instructions += "\n" + NumberedLines.overlayInstructions }
        let config = settings.configuration
        guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.missingModel
        }
        var request = try authorizedRequest(configuration: config, apiKey: options.apiKey, timeout: options.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if imageJPEG != nil, Self.isTextOnly(model, provider: settings.provider) {
            throw TranslationError.visionUnsupported
        }
        var body: [String: Any] = ["model": model, "stream": onPartial != nil]
        let images = imageJPEG.map { [$0] + imageDetails } ?? []
        let imageURLs = images.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
        func detailLabel(_ index: Int, type: String) -> [String: Any] {
            ["type": type, "text": "局部细节图\(index)：与第1张全图为同一张图片，仅供核对小字，不是新增场景。"]
        }
        if config.style == .anthropicMessages {
            body["system"] = instructions
            body["max_tokens"] = 8192
            if !images.isEmpty {
                var content: [[String: Any]] = []
                for (index, image) in images.enumerated() {
                    if index > 0 { content.append(detailLabel(index, type: "text")) }
                    content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]])
                }
                content.append(["type": "text", "text": input])
                body["messages"] = [["role": "user", "content": content]]
            } else { body["messages"] = [["role": "user", "content": input]] }
        } else if config.style == .responses {
            body["instructions"] = instructions
            if !imageURLs.isEmpty {
                var content: [[String: Any]] = [["type": "input_text", "text": input]]
                for (index, url) in imageURLs.enumerated() {
                    if index > 0 { content.append(detailLabel(index, type: "input_text")) }
                    content.append(["type": "input_image", "image_url": url, "detail": "high"])
                }
                body["input"] = [["role": "user", "content": content]]
            } else { body["input"] = input }
            body["store"] = false
        } else {
            var messages: [[String: Any]] = [["role": "system", "content": instructions]]
            if !imageURLs.isEmpty {
                var content: [[String: Any]] = [["type": "text", "text": input]]
                for (index, url) in imageURLs.enumerated() {
                    if index > 0 { content.append(detailLabel(index, type: "text")) }
                    content.append(["type": "image_url", "image_url": ["url": url, "detail": "high"]])
                }
                messages.append(["role": "user", "content": content])
            } else { messages.append(["role": "user", "content": input]) }
            body["messages"] = messages
        }
        Self.applyOutputLimits(to: &body, settings: settings, configuration: config, model: model)
        Self.applyReasoning(to: &body, settings: settings, configuration: config, model: model)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        var output: TranslationOutput
        if let onPartial {
            output = try await performStreaming(request, style: config.style,
                preview: layout != nil ? .blocks : (lines != nil ? .lines : .plain),
                onPartial: { partial in
                    let value = files.expanded(partial)
                    if !value.isEmpty { onPartial(value) }
                })
        } else {
            output = try Self.parseTranslation(try await perform(request), style: config.style)
        }
        if let layout {
            let blocks = try layout.restoreBlocks(output.text, strictNumbers: false, filenames: files)
            output.blocks = blocks
            output.text = blocks.map(\.text).joined(separator: "\n\n")
        } else if let lines {
            // Unfolded: pieces left empty are resolved once all requests are in.
            if let blocks = lines.restoreBlocks(output.text, filenames: files, allowGaps: true) {
                output.blocks = blocks
            } else if !files.isEmpty || lines.needsFallbackBlocks(output.text) {
                // A blank placeholder for a lost price is a missing row.
                // NumberedLines.completed checks the actual value after repair.
                output.blocks = lines.fallbackBlocks(output.text, filenames: files)
            } else {
                output.text = NumberedLines.plainText(output.text)
                guard !output.text.isEmpty else { throw TranslationError.emptyResponse }
                let rows = output.text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
                // A plain paragraph is still useful to read. Without a
                // one-to-one reply it cannot replace a verified screenshot.
                let unpaired = lines.source.count > 1 && rows.count != lines.source.count
                output.unverifiedCoverage = unpaired
                if !unpaired, rows.count == lines.source.count {
                    let aligned = lines.fallbackBlocks(output.text)
                    // A document-wide number match cannot detect two products
                    // trading prices. Retain the offending rows for review.
                    let mismatched = aligned.contains(where: ProfessionalLayout.hasNumberMismatch)
                    let checked = options.checkChinese ? Self.checkedChinese(aligned) : aligned
                    if mismatched { output.unverifiedCoverage = true }
                    if mismatched || checked.contains(where: { $0.untranslated == true || $0.missingLine == true ||
                        ScreenLabels.invalidShortAnswer($0.original ?? "", $0.text) }) {
                        output.blocks = checked
                    }
                }
                let numbers = output.blocks == nil && !ProfessionalLayout.equivalentNumbersMatch(source: clean, translated: output.text)
                if numbers { output.unverifiedCoverage = true }
                output.warning = LanguageIdentification.joined(output.warning,
                    unpaired ? "本次只返回整段译文，无法逐行对照，请核对原文。" : nil,
                    numbers ? "译文中的数字和原文不完全一样，请核对。" : nil)
            }
        }
        return output
    }

    /// Models their provider documents as text only; an image would be refused there.
    static func isTextOnly(_ model: String, provider: AIProvider) -> Bool {
        switch provider {
        case .deepSeek: return model.lowercased() == "deepseek-v4-pro"
        case .zhipu: return model.lowercased() == "glm-5.3"
        default: return false
        }
    }

    /// Fields a known model needs to return a whole answer, whatever the
    /// reasoning setting. Unknown models and other interface formats get nothing.
    static func applyOutputLimits(to body: inout [String: Any], settings: AppSettings,
                                  configuration config: ProviderConfiguration, model: String) {
        guard config.style == .chatCompletions else { return }
        let id = model.lowercased()
        switch settings.provider {
        case .doubao where id.hasPrefix("doubao-seed-2-1"):
            // Without a limit the answer stops at 4K tokens.
            body["max_tokens"] = 16_000
        case .kimi where id.hasPrefix("kimi-k3"):
            // Reasoning counts toward the limit; Kimi's documentation asks for 16000 or more.
            body["max_tokens"] = 16_000
        case .minimax where id.hasPrefix("minimax-m"):
            // Keeps the model's thinking out of the translated text.
            body["reasoning_split"] = true
            if id.hasPrefix("minimax-m3") { body["max_completion_tokens"] = 32_000 }
        default:
            break
        }
    }

    /// Reasoning fields. `nil` (自动) lowers reasoning for known model families
    /// (most of all in quick mode) and otherwise sends nothing; an explicit
    /// choice is sent in the provider's own format, and an unsupported choice
    /// surfaces as the provider's error message.
    static func applyReasoning(to body: inout [String: Any], settings: AppSettings,
                               configuration config: ProviderConfiguration, model: String) {
        guard let effort = config.reasoning, settings.provider.reasoningOptions.contains(effort) else {
            applyAutomaticReasoning(to: &body, settings: settings, configuration: config, model: model)
            return
        }
        let off = effort == .off
        let level = effort.rawValue
        if settings.provider == .qwen {
            if off, config.style != .anthropicMessages { body["enable_thinking"] = false }
            return
        }
        switch config.style {
        case .responses:
            body["reasoning"] = ["effort": off ? "none" : level]
        case .chatCompletions:
            switch settings.provider {
            case .deepSeek:
                body["thinking"] = ["type": off ? "disabled" : "enabled"]
                if !off { body["reasoning_effort"] = level }
            case .gemini:
                // Gemini 2.x Flash can turn thinking off; later models only go down to minimal.
                body["reasoning_effort"] = off ? (model.lowercased().hasPrefix("gemini-2") ? "none" : "minimal") : level
            case .doubao:
                body["thinking"] = ["type": off ? "disabled" : "enabled"]
                if !off { body["reasoning_effort"] = level }
            case .kimi:
                // K3 always thinks and takes low, high or max.
                body["reasoning_effort"] = threeStepEffort(effort)
            case .zhipu:
                let id = model.lowercased()
                if id.hasPrefix("glm-5.3") {
                    // Thinking cannot be turned off; these models take low, high or max.
                    body["reasoning_effort"] = threeStepEffort(effort)
                } else {
                    body["thinking"] = ["type": off ? "disabled" : "enabled"]
                    // Earlier models switch thinking on or off and have no effort level.
                    if !off, id.hasPrefix("glm-5.2") { body["reasoning_effort"] = level }
                }
            case .minimax:
                if model.lowercased().hasPrefix("minimax-m3.1") {
                    // Thinking is always on for this model; only the effort goes down.
                    body["reasoning_effort"] = off ? "low" : level
                } else {
                    // Other models think or do not, and ignore an effort level.
                    body["thinking"] = ["type": off ? "disabled" : "adaptive"]
                }
            default:
                body["reasoning_effort"] = off ? "none" : level
            }
        case .anthropicMessages:
            if settings.provider == .deepSeek {
                body["thinking"] = ["type": off ? "disabled" : "enabled"]
                if !off { body["output_config"] = ["effort": level] }
            } else {
                applyClaudeThinking(to: &body, effort: effort, model: model)
            }
        }
    }

    /// 关闭 and 低 share the lowest step on models that take only low, high and max.
    private static func threeStepEffort(_ effort: ReasoningEffort) -> String {
        switch effort {
        case .off, .low: return "low"
        case .medium: return "high"
        case .high: return "max"
        }
    }

    private static func applyClaudeThinking(to body: inout [String: Any], effort: ReasoningEffort, model: String) {
        let id = model.lowercased()
        // Older models only understand a fixed thinking budget and do not think unless asked.
        let budgetPrefixes = ["claude-3", "claude-haiku-4", "claude-sonnet-4-5", "claude-sonnet-4-0", "claude-sonnet-4-2",
                              "claude-opus-4-0", "claude-opus-4-1", "claude-opus-4-5", "claude-opus-4-2"]
        if budgetPrefixes.contains(where: { id.hasPrefix($0) }) || id == "claude-sonnet-4" || id == "claude-opus-4" {
            let budget: Int
            switch effort {
            case .off: return
            case .low: budget = 1_024
            case .medium: budget = 4_096
            case .high: budget = 8_192
            }
            // Thinking counts toward max_tokens; keep the translation's own room.
            body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            body["max_tokens"] = 8_192 + budget
            return
        }
        if effort == .off {
            if id.hasPrefix("claude-sonnet-5-5") {
                body["thinking"] = ["type": "between_tools"]
            } else if ["claude-opus-5-5", "claude-fable", "claude-mythos"].contains(where: { id.hasPrefix($0) }) {
                // Thinking cannot be turned off on these models; use the lowest effort.
                body["output_config"] = ["effort": "low"]
            } else {
                body["thinking"] = ["type": "disabled"]
            }
            return
        }
        body["thinking"] = ["type": "adaptive"]
        body["output_config"] = ["effort": effort.rawValue]
        body["max_tokens"] = 16_000
    }

    /// 自动: only documented fields for known model families; custom endpoints get nothing.
    private static func applyAutomaticReasoning(to body: inout [String: Any], settings: AppSettings,
                                                configuration config: ProviderConfiguration, model: String) {
        // DeepSeek defaults to high reasoning. 2.2: translation, 精细 included,
        // turns it off (measured 2.4 times faster on six samples with the same
        // quality); only 看图讲解 keeps low reasoning.
        // Never add provider-specific fields to an unknown/custom endpoint.
        if settings.provider == .deepSeek, ["deepseek-flash", "deepseek-v4-pro"].contains(model) {
            let think = settings.mode == .visual
            if config.style == .responses {
                body["reasoning"] = ["effort": think ? "low" : "none"]
            } else {
                body["thinking"] = ["type": think ? "enabled" : "disabled"]
                if think {
                    if config.style == .anthropicMessages { body["output_config"] = ["effort": "low"] }
                    else { body["reasoning_effort"] = "low" }
                }
            }
        }
        // 2.3: every translation, 简洁 and 精细 alike, asks for the least
        // thinking a known model allows; only 看图讲解 keeps its default
        // depth. 2.2 measured this on DeepSeek (12.8 s → 5.4 s for six
        // screenshots, same quality); the other families behaved the same way
        // for 简洁 since 1.3.3. An explicit choice on the model page still wins.
        let translating = settings.mode != .visual
        if translating {
            if settings.provider == .openAI {
                let efforts = ["gpt-6-luna": "none", "gpt-6-sol": "none", "gpt-6.1-sol": "low", "gpt-6-astra": "low"]
                if let effort = efforts[model] {
                    if config.style == .responses { body["reasoning"] = ["effort": effort] }
                    else if config.style == .chatCompletions { body["reasoning_effort"] = effort }
                }
            }
        }
        let id = model.lowercased()
        let quick = translating
        if quick, settings.provider == .claude, config.style == .anthropicMessages,
           ["claude-opus-5", "claude-sonnet-5", "claude-haiku-5", "claude-fable", "claude-mythos"].contains(where: { id.hasPrefix($0) }) {
            // The 5 series thinks adaptively by default (Sonnet 5.5 at high
            // effort). Low effort keeps a translation short; thinking stays
            // available, which Anthropic recommends over turning it off.
            body["output_config"] = ["effort": "low"]
        }
        // These models think at full depth unless told otherwise, which is slow
        // for a translation. Only model families whose fields are documented.
        guard config.style == .chatCompletions else { return }
        switch settings.provider {
        case .gemini where quick && id.hasPrefix("gemini-2.5-flash"):
            // 2.5 Flash and Flash-Lite can turn thinking off.
            body["reasoning_effort"] = "none"
        case .gemini where quick && id.contains("flash") && (id.hasPrefix("gemini-3") || id.hasPrefix("gemini-4")):
            // Thinking cannot be turned off on later models; minimal is their lowest level.
            body["reasoning_effort"] = "minimal"
        case .doubao where id.hasPrefix("doubao-seed-2-1"), .zhipu where id.hasPrefix("glm-5.2"):
            body["thinking"] = ["type": quick ? "disabled" : "enabled"]
            if !quick { body["reasoning_effort"] = "low" }
        case .kimi where id.hasPrefix("kimi-k3"), .zhipu where id.hasPrefix("glm-5.3"),
             .minimax where id.hasPrefix("minimax-m3.1"):
            // Thinking cannot be turned off here.
            body["reasoning_effort"] = "low"
        case .minimax where id == "minimax-m3":
            if quick { body["thinking"] = ["type": "disabled"] }
        default:
            break
        }
    }

    static func validateOutputLanguage(_ text: String, target: TargetLanguage, fromImage: Bool = false) throws {
        let scalars = text.unicodeScalars
        let han = scalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
        let kana = scalars.filter { (0x3040...0x30FF).contains($0.value) }.count
        let latin = scalars.filter { (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value) || (0xC0...0x24F).contains($0.value) }.count
        switch target {
        case .english, .french, .german, .spanish:
            // Catch an observed failure: English section headings with whole Chinese
            // paragraphs. Keep short names, IDs and bilingual terminology valid.
            let cjk = han + kana
            let sentences = text.filter { "。！？".contains($0) }.count
            if cjk >= 80, Double(cjk) > Double(latin) * 1.5, sentences >= 2 {
                throw TranslationError.unexpectedLanguage
            }
        case .korean:
            // Korean prose is written in Hangul; a long reply in kanji and kana is not Korean.
            guard !fromImage else { return }
            let hangul = scalars.filter { (0xAC00...0xD7AF).contains($0.value) }.count
            if han + kana >= 80, Double(hangul) < Double(han + kana) * 0.2 { throw TranslationError.unexpectedLanguage }
        case .russian:
            guard !fromImage else { return }
            let cyrillic = scalars.filter { (0x0400...0x04FF).contains($0.value) }.count
            if han + kana >= 80, Double(cyrillic) < Double(han + kana) * 0.5 { throw TranslationError.unexpectedLanguage }
            if latin >= 300, Double(cyrillic) < Double(latin) * 0.1 { throw TranslationError.unexpectedLanguage }
        case .traditionalChinese:
            guard !fromImage, kana >= 60 else { return }
            if Double(kana) / Double(han + kana) >= 0.25 { throw TranslationError.unexpectedLanguage }
        case .japanese:
            // Japanese prose always carries kana. A long reply with almost none and
            // several simplified-only characters is Chinese, not Japanese.
            guard !fromImage, han + kana >= 80, Double(kana) / Double(han + kana) < 0.08 else { return }
            let simplifiedOnly = Set("这们么吗还让给说时对过从个为发现经关东车门问间长无")
            if text.filter({ simplifiedOnly.contains($0) }).count >= 4 { throw TranslationError.unexpectedLanguage }
        case .simplifiedChinese:
            // Katakana names are normal in Chinese text; a quarter of kana is not.
            guard !fromImage, kana >= 60 else { return }
            if Double(kana) / Double(han + kana) >= 0.25 { throw TranslationError.unexpectedLanguage }
        }
    }

    func models(configuration: ProviderConfiguration, apiKey: String) async throws -> [String] {
        let request = try authorizedRequest(configuration: configuration, apiKey: apiKey,
                                            timeout: 15, models: true)
        let data = try await perform(request)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            throw TranslationError.malformedResponse
        }
        let models = Array(Set(items.compactMap { $0["id"] as? String })).sorted()
        guard !models.isEmpty else { throw TranslationError.emptyResponse }
        return models
    }

    /// A request that is not a translation: dictionary notes, or checking OCR
    /// lines against a screenshot. The reply is plain text; it gets no layout
    /// or language checks, and reasoning is kept low as for 简洁.
    func ask(_ input: String, instructions: String, settings: AppSettings, apiKey: String,
             timeout: TimeInterval = 30, imageJPEG: Data? = nil, onPartial: PartialHandler? = nil) async throws -> String {
        try Task.checkCancellation()
        var settings = settings
        settings.mode = .quick
        let config = settings.configuration
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw TranslationError.missingModel }
        if imageJPEG != nil, Self.isTextOnly(model, provider: settings.provider) { throw TranslationError.visionUnsupported }
        var request = try authorizedRequest(configuration: config, apiKey: apiKey, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": model, "stream": onPartial != nil]
        let imageURL = imageJPEG.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
        switch config.style {
        case .anthropicMessages:
            body["system"] = instructions
            body["max_tokens"] = 4096
            var content: [[String: Any]] = []
            if let imageJPEG {
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": imageJPEG.base64EncodedString()]])
            }
            content.append(["type": "text", "text": input])
            body["messages"] = [["role": "user", "content": content]]
        case .responses:
            body["instructions"] = instructions
            if let imageURL {
                body["input"] = [["role": "user", "content": [["type": "input_text", "text": input],
                                                             ["type": "input_image", "image_url": imageURL, "detail": "high"]]]]
            } else { body["input"] = input }
            body["store"] = false
        case .chatCompletions:
            let user: Any = imageURL.map { [["type": "text", "text": input], ["type": "image_url", "image_url": ["url": $0, "detail": "high"]]] } ?? input
            body["messages"] = [["role": "system", "content": instructions], ["role": "user", "content": user]]
        }
        Self.applyOutputLimits(to: &body, settings: settings, configuration: config, model: model)
        Self.applyReasoning(to: &body, settings: settings, configuration: config, model: model)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let output: TranslationOutput
        if let onPartial { output = try await performStreaming(request, style: config.style, preview: .plain, onPartial: onPartial) }
        else { output = try Self.parseTranslation(try await perform(request), style: config.style) }
        let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranslationError.emptyResponse }
        return text
    }

    private func authorizedRequest(configuration: ProviderConfiguration, apiKey: String,
                                   timeout: TimeInterval, models: Bool = false) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TranslationError.missingKey }
        guard !key.contains("\n"), !key.contains("\r") else { throw TranslationError.credentialUnavailable }
        var request = URLRequest(url: try Self.endpoint(configuration: configuration, models: models))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if configuration.style == .anthropicMessages {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        do {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw TranslationError.malformedResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw ProviderErrorMessage.error(status: http.statusCode, body: data, secrets: Self.secrets(of: request))
            }
            guard data.count <= 2_000_000 else { throw TranslationError.malformedResponse }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as TranslationError { throw error }
        catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.code == .timedOut ? TranslationError.timeout : TranslationError.network
        } catch { throw TranslationError.network }
    }

    /// The credential sent with a request, so an echoed key is never shown.
    private static func secrets(of request: URLRequest) -> [String] {
        var values: [String] = []
        if let key = request.value(forHTTPHeaderField: "x-api-key") { values.append(key) }
        if let auth = request.value(forHTTPHeaderField: "Authorization") {
            values.append(auth.hasPrefix("Bearer ") ? String(auth.dropFirst(7)) : auth)
        }
        return values
    }

    enum PreviewStyle { case plain, blocks, lines }

    private func performStreaming(_ request: URLRequest, style: APIStyle, preview previewStyle: PreviewStyle,
                                  onPartial: PartialHandler) async throws -> TranslationOutput {
        #if canImport(FoundationNetworking)
        return try Self.parseTranslation(try await perform(request), style: style)
        #else
        let secrets = Self.secrets(of: request)
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw TranslationError.malformedResponse }
            guard (200..<300).contains(http.statusCode) else {
                var body = Data()
                for try await byte in bytes {
                    body.append(byte)
                    if body.count >= 65_536 { break }
                }
                throw ProviderErrorMessage.error(status: http.statusCode, body: body, secrets: secrets)
            }
            var accumulator = TranslationStreamAccumulator(style: style)
            var plainBody: [String] = []
            var isEventStream: Bool?
            var received = 0
            var lastEmit: TimeInterval = 0
            var splitter = ServerEventLineSplitter()
            func handle(_ line: String) throws {
                received += line.utf8.count + 1
                guard received <= 2_000_000 else { throw TranslationError.malformedResponse }
                if isEventStream == nil {
                    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    // Some compatible endpoints ignore "stream" and answer with plain JSON.
                    isEventStream = TranslationStreamAccumulator.isEventLine(line)
                }
                guard isEventStream == true else { plainBody.append(line); return }
                guard try accumulator.consume(line: line, secrets: secrets) else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - lastEmit >= 0.08 else { return }
                let preview: String
                switch previewStyle {
                case .blocks: preview = StreamingPreview.blocksText(accumulator.text)
                case .lines: preview = NumberedLines.plainText(accumulator.text)
                case .plain: preview = accumulator.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !preview.isEmpty else { return }
                lastEmit = now
                onPartial(preview)
            }
            for try await byte in bytes {
                if splitter.bufferedBytes % 4096 == 0 {
                    try Task.checkCancellation()
                    guard splitter.bufferedBytes < 4 * 1024 * 1024 else { throw TranslationError.streamFailure("响应单行过长") }
                }
                guard let line = try splitter.push(byte) else { continue }
                try Task.checkCancellation()
                try handle(line)
            }
            if let line = try splitter.flush() { try handle(line) }
            try Task.checkCancellation()
            if isEventStream == true { return try accumulator.finish() }
            return try Self.parseTranslation(Data(plainBody.joined(separator: "\n").utf8), style: style)
        } catch is CancellationError { throw CancellationError() }
        catch let error as TranslationError { throw error }
        catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.code == .timedOut ? TranslationError.timeout : TranslationError.network
        } catch { throw TranslationError.network }
        #endif
    }

    static func parseTranslation(_ data: Data, style: APIStyle) throws -> TranslationOutput {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.malformedResponse
        }
        if style == .responses, root["status"] as? String == "failed" { throw TranslationError.modelFailed }
        if let error = root["error"], !(error is NSNull) { throw TranslationError.malformedResponse }
        var text: String
        let warning: String? = nil
        if style == .anthropicMessages {
            guard let content = root["content"] as? [[String: Any]] else { throw TranslationError.malformedResponse }
            text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if let reason = root["stop_reason"] as? String, !["end_turn", "stop_sequence", "refusal"].contains(reason) { throw TranslationError.incompleteTranslation }
            if root["stop_reason"] as? String == "refusal" { throw TranslationError.modelRefused }
        } else if style == .chatCompletions {
            guard let choices = root["choices"] as? [[String: Any]], let first = choices.first,
                  let message = first["message"] as? [String: Any] else {
                throw TranslationError.malformedResponse
            }
            if first["finish_reason"] as? String == "content_filter" ||
                (message["refusal"] as? String)?.isEmpty == false { throw TranslationError.modelRefused }
            if let content = message["content"] as? String { text = content }
            else if let content = message["content"] as? [[String: Any]] {
                text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
            } else { text = "" }
            if let reason = first["finish_reason"] as? String, reason != "stop" { throw TranslationError.incompleteTranslation }
        } else {
            guard let output = root["output"] as? [[String: Any]] else {
                throw TranslationError.malformedResponse
            }
            if output.contains(where: { item in
                (item["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "refusal" } == true
            }) { throw TranslationError.modelRefused }
            // A reasoning item may precede the output message; never assume output[0] is text.
            let parts = output.filter { $0["type"] as? String == "message" }
                .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .filter { $0["type"] as? String == "output_text" }
                .compactMap { $0["text"] as? String }
            text = parts.joined(separator: "\n")
            if let status = root["status"] as? String, status != "completed", status != "failed" { throw TranslationError.incompleteTranslation }
        }
        text = TranslationFormatting.normalized(text)
        guard !text.isEmpty else { throw TranslationError.emptyResponse }
        return TranslationOutput(text: text, warning: warning)
    }
}
