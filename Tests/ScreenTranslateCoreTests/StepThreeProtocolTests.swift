import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

final class StepThreeProtocolTests: XCTestCase {
    private let endpoints: [(AIProvider, String, APIStyle)] = [
        (.claude, "https://api.anthropic.com/v1", .anthropicMessages),
        (.openAI, "https://api.openai.com/v1", .responses),
        (.deepSeek, "https://api.deepseek.com", .chatCompletions),
        (.qwen, "https://dashscope-us.aliyuncs.com/compatible-mode/v1", .chatCompletions),
        (.doubao, "https://ark.cn-beijing.volces.com/api/v3", .chatCompletions),
        (.kimi, "https://api.moonshot.cn/v1", .chatCompletions),
        (.zhipu, "https://open.bigmodel.cn/api/paas/v4", .chatCompletions),
        (.minimax, "https://api.minimax.cn/v1", .chatCompletions),
        (.gemini, "https://generativelanguage.googleapis.com/v1beta/openai", .chatCompletions),
        (.custom, "", .chatCompletions)
    ]

    private func replies(_ style: APIStyle) -> (json: String, delta: String, end: String) {
        switch style {
        case .chatCompletions:
            return (#"{"error":null,"choices":[{"message":{"content":"茶"},"finish_reason":"stop"}]}"#,
                    #"data: {"error":null,"choices":[{"delta":{"content":"茶"}}]}"#, "data: [DONE]")
        case .responses:
            return (#"{"error":null,"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"茶"}]}]}"#,
                    #"data: {"error":null,"type":"response.output_text.delta","delta":"茶"}"#,
                    #"data: {"type":"response.completed","response":{"status":"completed"}}"#)
        case .anthropicMessages:
            return (#"{"error":null,"stop_reason":"end_turn","content":[{"type":"text","text":"茶"}]}"#,
                    #"data: {"error":null,"type":"content_block_delta","delta":{"type":"text_delta","text":"茶"}}"#,
                    #"data: {"type":"message_stop"}"#)
        }
    }

    func testEveryPresetAndCustomProtocolThroughInterceptedHTTP() async throws {
        XCTAssertEqual(Set(endpoints.map { $0.0 }), Set(AIProvider.allCases))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.registry.set(nil) }
        let client = APIClient(session: session)
        let token = UUID().uuidString
        for (kind, base, defaultStyle) in endpoints {
            var initial = AppSettings()
            initial.provider = kind
            initial.source = .english
            XCTAssertEqual(initial.configuration.baseURL, base)
            XCTAssertEqual(initial.configuration.style, defaultStyle)
            if kind == .custom { initial.configuration.baseURL = "https://mock.test/v1" }
            let styles: [APIStyle] = kind == .custom ? [.chatCompletions, .responses, .anthropicMessages] : [defaultStyle]
            for style in styles {
                var draft = initial
                let model = "offline-" + kind.rawValue + "-" + style.rawValue
                draft.updateConfiguration(for: kind.rawValue) { $0.upsert(.init(id: model, style: style), provider: kind) }
                draft.activate(kind.rawValue, model: model)
                XCTAssertNotEqual(initial.configuration.model, model)
                let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(draft))
                XCTAssertEqual(saved.configuration.model, model)
                XCTAssertEqual(saved.configuration.style, style)
                let url = saved.configuration.baseURL + "/" + style.route
                let response = replies(style)
                let counter = RequestCounter()
                func reply(_ data: String, stream: Bool, status: Int = 200) {
                    StubURLProtocol.registry.set({ request in
                        counter.increment()
                        XCTAssertEqual(request.url?.absoluteString, url)
                        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
                        XCTAssertEqual(body["model"] as? String, model)
                        XCTAssertEqual(body["stream"] as? Bool, stream)
                        let header = style == .anthropicMessages ? "x-api-key" : "Authorization"
                        XCTAssertTrue(request.value(forHTTPHeaderField: header)?.contains(token) == true)
                        XCTAssertNotNil(body[style == .responses ? "input" : "messages"])
                        return (status, Data(data.utf8))
                    }, proofreading: true)
                }
                reply(response.json, stream: false)
                let full = try await client.translate("Tea", settings: saved, apiKey: token)
                XCTAssertEqual(full.text, "茶")
                let events = response.delta + "\n\n"
                reply(events + response.end + "\n\n", stream: true)
                let streamed = try await client.translate("Tea", settings: saved, apiKey: token, onPartial: { _ in })
                XCTAssertEqual(streamed.text, full.text)
                reply(events, stream: true)
                do {
                    _ = try await client.translate("Tea", settings: saved, apiKey: token, onPartial: { _ in })
                    XCTFail("Truncated stream committed")
                } catch { XCTAssertEqual(error as? TranslationError, .incompleteTranslation) }
                for code in [401, 402, 403, 404, 429, 500, 503] {
                    reply("{\"error\":{\"message\":\"Denied \(token)\"}}", stream: false, status: code)
                    do {
                        _ = try await client.translate("Tea", settings: saved, apiKey: token)
                        XCTFail("HTTP error committed")
                    } catch {
                        XCTAssertTrue(error.localizedDescription.contains(String(code)))
                        XCTAssertFalse(error.localizedDescription.contains(token))
                    }
                }
                for code in [URLError.timedOut, .cancelled] {
                    StubURLProtocol.registry.set({ _ in counter.increment(); throw URLError(code) }, proofreading: true)
                    do {
                        _ = try await client.translate("Tea", settings: saved, apiKey: token)
                        XCTFail("Transport failure committed")
                    } catch {
                        if code == .cancelled { XCTAssertTrue(error is CancellationError) }
                        else { XCTAssertEqual(error as? TranslationError, .timeout) }
                    }
                }
                XCTAssertEqual(counter.value, 12)
            }
        }
    }

    func testDamagedEventsNeverBecomeSuccessfulAfterEndMarker() throws {
        for style in [APIStyle.chatCompletions, .responses, .anthropicMessages] {
            var stream = TranslationStreamAccumulator(style: style)
            _ = try stream.consume(line: replies(style).delta)
            XCTAssertThrowsError(try stream.consume(line: #"data: {"value":"\uD800broken"}"#))
            XCTAssertThrowsError(try stream.consume(line: "data: {\"value\":\"\u{0001}\"}"))
            _ = try stream.consume(line: replies(style).end)
            XCTAssertThrowsError(try stream.finish())
        }
        var invalid = ServerEventLineSplitter()
        _ = try invalid.push(0xff)
        XCTAssertThrowsError(try invalid.flush())
        let answer = #"{"error":{"message":"Denied"},"choices":[{"message":{"content":"success"}}]}"#
        XCTAssertThrowsError(try APIClient.parseTranslation(Data(answer.utf8), style: .chatCompletions))
    }
}
