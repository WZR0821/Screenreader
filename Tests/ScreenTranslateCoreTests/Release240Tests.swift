import XCTest
#if canImport(ScreenTranslateCore)
@testable import ScreenTranslateCore
#else
@testable import ScreenTranslate
#endif

/// 2.4.0: the dictionary's own text size. The step is a number of Dynamic
/// Type sizes above the system's (-1 小 ... 4 特大); 0 is the system's size,
/// settings saved by older versions have none, and the saved value is kept
/// inside the range whatever the file says.
final class Release240Tests: XCTestCase {
    // MARK: 档位换算

    func testStepIsClampedAtBothEndsAndKeptInside() {
        XCTAssertEqual(DictionaryTextStep.range, -1...4)
        XCTAssertEqual(DictionaryTextStep.standard, 0)
        for step in -1...4 { XCTAssertEqual(DictionaryTextStep.clamped(step), step) }
        XCTAssertEqual(DictionaryTextStep.clamped(-2), -1)
        XCTAssertEqual(DictionaryTextStep.clamped(-100), -1)
        XCTAssertEqual(DictionaryTextStep.clamped(5), 4)
        XCTAssertEqual(DictionaryTextStep.clamped(9), 4)
        XCTAssertEqual(DictionaryTextStep.clamped(Int.max), 4)
        XCTAssertEqual(DictionaryTextStep.clamped(Int.min), -1)
    }

    func testSizeAtTheSystemDefaultMovesOneSizePerStep() {
        let system = DictionaryTextStep.systemDefault
        XCTAssertEqual(system, 3)
        let expected: [Int: Int] = [-1: 2, 0: 3, 1: 4, 2: 5, 3: 6, 4: 7]
        for (step, size) in expected {
            XCTAssertEqual(DictionaryTextStep.size(system: system, step: step), size, "step \(step)")
        }
    }

    func testSizeStaysInsideTheTwelveDynamicTypeSizes() {
        XCTAssertEqual(DictionaryTextStep.sizeCount, 12)
        XCTAssertEqual(DictionaryTextStep.size(system: 10, step: 4), 11, "the top is the largest accessibility size")
        XCTAssertEqual(DictionaryTextStep.size(system: 11, step: 4), 11)
        XCTAssertEqual(DictionaryTextStep.size(system: 9, step: 4), 11)
        XCTAssertEqual(DictionaryTextStep.size(system: 0, step: -1), 0, "the bottom is extra small")
        XCTAssertEqual(DictionaryTextStep.size(system: 1, step: -1), 0)
        XCTAssertEqual(DictionaryTextStep.size(system: 0, step: 0), 0)
        // A system index outside the table is held inside it first.
        XCTAssertEqual(DictionaryTextStep.size(system: 40, step: 0), 11)
        XCTAssertEqual(DictionaryTextStep.size(system: -5, step: 1), 1)
        for system in 0..<DictionaryTextStep.sizeCount {
            for step in -3...8 {
                let size = DictionaryTextStep.size(system: system, step: step)
                XCTAssertTrue((0..<DictionaryTextStep.sizeCount).contains(size), "system \(system) step \(step)")
            }
        }
    }

    func testAStepOutsideTheRangeCountsAsTheNearestEnd() {
        XCTAssertEqual(DictionaryTextStep.size(system: 3, step: 9), DictionaryTextStep.size(system: 3, step: 4))
        XCTAssertEqual(DictionaryTextStep.size(system: 3, step: 9), 7)
        XCTAssertEqual(DictionaryTextStep.size(system: 3, step: -9), DictionaryTextStep.size(system: 3, step: -1))
        XCTAssertEqual(DictionaryTextStep.size(system: 3, step: -9), 2)
    }

    func testEachStepHasItsOwnTitle() {
        XCTAssertEqual(DictionaryTextStep.titles, ["小", "标准", "大", "较大", "很大", "特大"])
        XCTAssertEqual(DictionaryTextStep.titles.count, DictionaryTextStep.range.count)
        XCTAssertEqual(DictionaryTextStep.title(-1), "小")
        XCTAssertEqual(DictionaryTextStep.title(0), "标准")
        XCTAssertEqual(DictionaryTextStep.title(1), "大")
        XCTAssertEqual(DictionaryTextStep.title(2), "较大")
        XCTAssertEqual(DictionaryTextStep.title(3), "很大")
        XCTAssertEqual(DictionaryTextStep.title(4), "特大")
        XCTAssertEqual(DictionaryTextStep.title(9), "特大", "an out-of-range step is named by the end it is held to")
        XCTAssertEqual(DictionaryTextStep.title(-9), "小")
        XCTAssertEqual(Set(DictionaryTextStep.titles).count, 6)
    }

    func testBodyPointsGrowWithTheSizeAndMatchAppleTable() {
        XCTAssertEqual(DictionaryTextStep.bodyPoints.count, DictionaryTextStep.sizeCount)
        XCTAssertEqual(DictionaryTextStep.bodyPoints[DictionaryTextStep.systemDefault], 17)
        XCTAssertEqual(zip(DictionaryTextStep.bodyPoints, DictionaryTextStep.bodyPoints.dropFirst()).filter { $0 >= $1 }.count, 0)
    }

    // MARK: 设置的保存与读取

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testANewSettingsValueStartsAtTheSystemSize() {
        XCTAssertEqual(AppSettings().dictionaryTextStep, 0)
        XCTAssertEqual(AppSettings().dictionaryTextStep, DictionaryTextStep.standard)
    }

    func testSettingsSavedBefore240DecodeToTheStandardStep() throws {
        var json = try object(JSONEncoder().encode(AppSettings()))
        json.removeValue(forKey: "dictionaryTextStep")
        XCTAssertNil(json["dictionaryTextStep"])
        let old = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: old).dictionaryTextStep, 0)
        // The same for the smallest file an older version could have written.
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"reader":{}}"#.utf8)).dictionaryTextStep, 0)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).dictionaryTextStep, 0)
    }

    func testAChosenStepSurvivesASaveAndLoad() throws {
        for step in DictionaryTextStep.range {
            var value = AppSettings()
            value.dictionaryTextStep = step
            let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(value))
            XCTAssertEqual(decoded.dictionaryTextStep, step)
            XCTAssertEqual(decoded, value)
        }
        var value = AppSettings(); value.dictionaryTextStep = 3
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(value)).dictionaryTextStep, 3)
    }

    func testASavedStepOutsideTheRangeIsHeldInside() throws {
        let high = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"dictionaryTextStep": 9}"#.utf8))
        XCTAssertEqual(high.dictionaryTextStep, 4)
        let low = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"dictionaryTextStep": -5}"#.utf8))
        XCTAssertEqual(low.dictionaryTextStep, -1)
        let inside = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"dictionaryTextStep": 2}"#.utf8))
        XCTAssertEqual(inside.dictionaryTextStep, 2)
        // A step set in code is held inside the range by `normalizePreferences`.
        var value = AppSettings(); value.dictionaryTextStep = 12
        value.normalizePreferences()
        XCTAssertEqual(value.dictionaryTextStep, 4)
        value.dictionaryTextStep = -3
        value.normalizePreferences()
        XCTAssertEqual(value.dictionaryTextStep, -1)
    }

    func testAnUnreadableStepFallsBackToTheStandardOneWithoutLosingTheRest() throws {
        let json = Data(#"{"dictionaryTextStep": "big", "target": "English", "historyLimit": 100}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(decoded.dictionaryTextStep, 0)
        XCTAssertEqual(decoded.target, .english)
        XCTAssertEqual(decoded.historyLimit, 100)
    }

    func testTheStandardStepIsLeftOutOfTheSavedFile() throws {
        var value = AppSettings()
        XCTAssertNil(try object(JSONEncoder().encode(value))["dictionaryTextStep"],
                     "versions before 2.4 never see the key unless the user chose a size")
        value.dictionaryTextStep = 2
        XCTAssertEqual(try object(JSONEncoder().encode(value))["dictionaryTextStep"] as? Int, 2)
        value.dictionaryTextStep = -1
        XCTAssertEqual(try object(JSONEncoder().encode(value))["dictionaryTextStep"] as? Int, -1)
        value.dictionaryTextStep = 0
        XCTAssertNil(try object(JSONEncoder().encode(value))["dictionaryTextStep"])
    }

    func testTheStepDoesNotChangeOtherSettings() throws {
        var value = AppSettings()
        value.dictionaryTextStep = 4
        value.historyLimit = 100
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded.historyLimit, 100)
        XCTAssertEqual(decoded.reader, ReaderPreferences())
        XCTAssertEqual(decoded.dictionaryTextStep, 4)
    }
}
