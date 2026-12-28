import SwiftUI
@preconcurrency import Translation

/// Extensions have their own sandbox. Sharing text never implicitly authorizes
/// uploading it, even when a DeepSeek key was saved on an earlier invocation.
struct SelectionView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let text: String
    let allowsReplacement: Bool
    var systemHeader = false
    let finish: (String?) -> Void
    @State private var source = SourceLanguage.automatic
    @State private var target = TargetLanguage.simplifiedChinese
    @State private var ai = false
    @State private var key = ""
    @State private var configured = false
    @State private var saved = false
    @State private var result = ""
    @State private var error: String?
    @State private var request: UUID?
    private let keys = KeychainStore(service: "reader.selection.deepseek")

    var body: some View {
        VStack(spacing: ReaderDesign.controlSpacing) {
            if !systemHeader {
                HStack {
                    Label("读屏翻译", systemImage: "character.bubble").font(ReaderDesign.title)
                    Spacer()
                    Button("完成") { request = nil; finish(nil) }
                        .accessibilityIdentifier("selectionClose")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: ReaderDesign.contentSpacing) {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("没有收到文字，请在原应用里选中文字后再试。")
                    } else {
                        Text(text).lineLimit(4).foregroundStyle(.secondary).textSelection(.enabled)
                        let pair = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                        pair {
                            Picker("原文", selection: $source) {
                                ForEach(SourceLanguage.allCases) { Text($0.title).tag($0) }
                            }
                            Image(systemName: typeSize.isAccessibilitySize ? "arrow.down" : "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                            Picker("译文", selection: $target) {
                                ForEach(TargetLanguage.allCases) { Text($0.title).tag($0) }
                            }
                        }
                        let methodPicker = Picker("翻译方式", selection: $ai) {
                            Text("系统翻译").tag(false)
                            Text("DeepSeek").tag(true)
                        }
                        if typeSize.isAccessibilitySize {
                            methodPicker.pickerStyle(.menu)
                        } else {
                            methodPicker.pickerStyle(.segmented)
                        }
                        if ai {
                            Text("点翻译会把所选文字发送至 DeepSeek。此入口单独保管密钥。").font(.footnote)
                            if saved {
                                Button("移除此入口的密钥", role: .destructive) {
                                    do { try keys.write("", account: "key"); key = ""; saved = false; clear() }
                                    catch { self.error = error.localizedDescription }
                                }
                            } else {
                                SecureField("DeepSeek API Key", text: $key).textFieldStyle(.roundedBorder)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                Button("存入本机钥匙串") {
                                    do { try keys.write(key, account: "key"); saved = true; error = nil }
                                    catch { self.error = error.localizedDescription }
                                }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        if let request {
                            let srcLang = source.targetLanguage
                                ?? LanguageIdentification.quickSource(text, enabled: TargetLanguage.allCases, origin: .external)
                            let words = StageWordsCatalog.pair(for: .translating, sourceLanguage: srcLang)
                            VStack(alignment: .leading, spacing: 12) {
                                StageWords(
                                    upperText: words.upper,
                                    lowerText: words.lower,
                                    preferredSize: 34,
                                    minSize: 24,
                                    lowerColor: Color.primary
                                )
                                Button("停止") { clear() }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.vertical, 6)
                            SelectionRequest(text: text, source: source, target: target, key: ai ? key : nil) { outcome in
                                guard self.request == request else { return }
                                self.request = nil
                                do { result = try outcome.get() }
                                catch { self.error = error.localizedDescription }
                            }.id(request)
                        } else {
                            Button("翻译") { clear(); request = UUID() }
                                .buttonStyle(.borderedProminent).disabled(ai && key.isEmpty)
                        }
                        if let error { Label(error, systemImage: "exclamationmark.triangle").font(ReaderDesign.message).foregroundStyle(.primary) }
                        if !result.isEmpty {
                            Divider()
                            Text(result).font(.title3).textSelection(.enabled)
                            HStack {
                                ShareLink(item: result) { Label("分享译文", systemImage: "square.and.arrow.up") }
                                Spacer()
                                if allowsReplacement { Button("用译文替换") { finish(result) } }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(ReaderDesign.inset).background(Color(uiColor: .systemBackground))
        .onAppear {
            guard !configured else { return }
            configured = true
            if let value = try? keys.read(account: "key"), !value.isEmpty { key = value; saved = true }
            if LanguageIdentification.quickSource(text, enabled: TargetLanguage.allCases, origin: .external) == target { target = .english }
        }
        .onChange(of: source) { clear() }
        .onChange(of: target) { clear() }
        .onChange(of: ai) { clear() }
        .onChange(of: key) { clear() }
        .onDisappear { request = nil }
    }

    private func clear() { request = nil; result = ""; error = nil }
}

private struct SelectionRequest: View {
    let text: String
    let source: SourceLanguage
    let target: TargetLanguage
    let key: String?
    let completed: (Result<String, Error>) -> Void
    var body: some View {
        Color.clear.frame(height: 1)
            .task {
                do {
                    let clean = try TextPreparation.validated(text)
                    guard source.targetLanguage != target else { throw TranslationError.systemLanguageUnsupported }
                    guard let key else { return }
                    var settings = AppSettings()
                    settings.enabledLanguages = TargetLanguage.allCases
                    settings.target = target
                    settings.source = source
                    settings.smartTarget = false
                    let answer = try await APIClient().translate(clean, settings: settings, apiKey: key)
                    if !Task.isCancelled { completed(.success(answer.text)) }
                } catch { if !Task.isCancelled { completed(.failure(error)) } }
            }
            .translationTask(key == nil && source.targetLanguage != target ? .init(
                source: source.targetLanguage.map { Locale.Language(identifier: $0.languageCode) },
                target: Locale.Language(identifier: target.languageCode)) : nil) { session in
                guard key == nil else { return }
                do {
                    let clean = try TextPreparation.validated(text)
                    let answer = try await session.translate(clean)
                    if !Task.isCancelled { completed(.success(answer.targetText)) }
                } catch { if !Task.isCancelled { completed(.failure(error)) } }
            }
    }
}
