import GlintCore
import XCTest

@testable import GlintUI

final class OverviewFormattingTests: XCTestCase {
    func testStatusFlowUsesTargetLanguageInsteadOfRecognition() {
        let japanese = OverviewFormatting.statusSteps(
            target: .japanese,
            mode: .dictionaryFirst,
            modelName: "Apple 翻译",
            hasDictionary: false
        )
        XCTAssertEqual(
            japanese.map(\.title),
            ["输入", "目标语言", "策略", "翻译"]
        )
        XCTAssertEqual(japanese[1].value, "日语")
        XCTAssertEqual(japanese[2].value, "模型翻译")

        let english = OverviewFormatting.statusSteps(
            target: .english,
            mode: .smartFusion,
            modelName: "Apple 翻译",
            hasDictionary: true
        )
        XCTAssertEqual(english[2].value, "智能融合")
    }

    func testDwellDurationUsesMilliseconds() {
        XCTAssertEqual(OverviewFormatting.dwellDuration(0.08), "80 ms")
        XCTAssertEqual(OverviewFormatting.dwellDuration(0.3), "300 ms")
    }

    func testAppearanceUsesSystemGlassWithoutCustomOpacity() {
        XCTAssertEqual(
            OverviewFormatting.appearance(
                backgroundStyle: .darkGlass,
                hudOpacity: 0.8,
                hudFontSize: 15,
                candidateSpacing: 5
            ),
            "系统玻璃 · 字号 15 pt · 间距 5 pt"
        )
    }

    func testAppearanceUsesFrostedGlassWithoutCustomOpacity() {
        XCTAssertEqual(
            OverviewFormatting.appearance(
                backgroundStyle: .frostedGlass,
                hudOpacity: 0.92,
                hudFontSize: 15,
                candidateSpacing: 5
            ),
            "磨砂玻璃 · 字号 15 pt · 间距 5 pt"
        )
    }

    func testAppearanceSummarizesSolidOpacitySizeAndSpacing() {
        XCTAssertEqual(
            OverviewFormatting.appearance(
                backgroundStyle: .solid,
                hudOpacity: 0.8,
                hudFontSize: 15,
                candidateSpacing: 5
            ),
            "背景不透明度 80% · 字号 15 pt · 间距 5 pt"
        )
        XCTAssertEqual(
            OverviewFormatting.appearance(
                backgroundStyle: .solid,
                hudOpacity: 1,
                hudFontSize: 13,
                candidateSpacing: 0
            ),
            "背景不透明度 100% · 字号 13 pt · 间距 0 pt"
        )
    }

    func testDictionaryCoverageDescribesCoreRoles() {
        XCTAssertEqual(
            OverviewFormatting.dictionaryCoverage,
            "基础释义 · 词频排序 · 扩展词条"
        )
    }

    func testCompactModelNameDropsRedundantLanguagePair() {
        XCTAssertEqual(
            OverviewFormatting.compactModelName(
                "OPUS-MT Chinese-English"
            ),
            "OPUS-MT"
        )
        XCTAssertEqual(
            OverviewFormatting.compactModelName("Qwen3 0.6B"),
            "Qwen3 0.6B"
        )
        XCTAssertEqual(
            OverviewFormatting.compactModelName("Index-Translate 2B"),
            "Index-Translate"
        )
        XCTAssertEqual(
            OverviewFormatting.compactModelName("未安装"),
            "未安装"
        )
    }

    func testShortcutHintShowsInsertionAndSpeechRanges() {
        XCTAssertEqual(
            OverviewFormatting.shortcutHint(
                insertionShortcut:
                    TranslationInsertionShortcut(modifiers: [.option]),
                speechShortcut:
                    TranslationInsertionShortcut(modifiers: [.command]),
                maximumTranslationCount: 4
            ),
            "按 ⌥1–⌥4 插入译文 · ⌘1–⌘4 朗读译文"
        )
    }

    func testShortcutHintUsesSingleNumberForSingleTranslation() {
        XCTAssertEqual(
            OverviewFormatting.shortcutHint(
                insertionShortcut:
                    TranslationInsertionShortcut(modifiers: [.option]),
                speechShortcut: nil,
                maximumTranslationCount: 1
            ),
            "按 ⌥1 插入译文"
        )
    }

    func testShortcutHintShowsOnlyEnabledAction() {
        XCTAssertEqual(
            OverviewFormatting.shortcutHint(
                insertionShortcut: nil,
                speechShortcut:
                    TranslationInsertionShortcut(modifiers: [.command]),
                maximumTranslationCount: 3
            ),
            "按 ⌘1–⌘3 朗读译文"
        )
    }

    func testShortcutHintPromptsForConfigurationWhenDisabled() {
        XCTAssertEqual(
            OverviewFormatting.shortcutHint(
                insertionShortcut: nil,
                speechShortcut: nil,
                maximumTranslationCount: 4
            ),
            "在“通用配置”中设置译文快捷键"
        )
    }
}

extension OverviewFormattingTests {
    func testConfiguredFrenchDictionaryAppearsWithoutLanguageSpecificRules() {
        XCTAssertEqual(
            OverviewFormatting.translationSources(target: .french, hasDictionary: true),
            "模型 + 法语词典"
        )
        let steps = OverviewFormatting.statusSteps(
            target: .french, mode: .dictionaryFirst, modelName: "Apple 翻译",
            hasDictionary: true
        )
        XCTAssertEqual(steps[2].value, TranslationMode.dictionaryFirst.title)
        XCTAssertEqual(
            OverviewFormatting.translationSources(target: .spanish, hasDictionary: false),
            "模型翻译"
        )
        XCTAssertEqual(
            OverviewFormatting.translationSources(target: .english, hasDictionary: true),
            "模型 + 英文词典"
        )
    }
}
