import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

enum TextSamples {
    static let widths: [CGFloat] = [320, 375, 393, 430, 744, 1024]

    struct Sample: Sendable {
        let name: String
        let text: String
        let maxLines: Int?
    }

    static let long = "The second page came back empty after its cursor expired, so the loader now refreshes the cursor before every request and retries once when the server says the cursor is stale. "
    static let emoji = "Deploy finished 🚀✅ for 👩‍👩‍👧‍👦 the whole team in 🇹🇷 and 🇯🇵, with 17 checks passing 🎉 and one flaky test 🐢 retried twice before it settled. "
    static let hebrew = "הבדיקות הסתיימו עם כישלון אחד: העמוד השני חזר ריק אחרי שהסמן פג, ולכן הטוען מרענן עכשיו את הסמן לפני כל בקשה. "
    static let arabic = "انتهت الاختبارات بفشل واحد: عادت الصفحة الثانية فارغة بعد انتهاء صلاحية المؤشر، لذلك يحدّث المحمّل المؤشر الآن قبل كل طلب. "
    static let mixed = "Build \u{2067}שלום עולם\u{2069} finished in 42 s — مرحبا بالعالم and PageLoader.swift. "

    static let samples: [Sample] = [
        Sample(name: "one line", text: "17 passed", maxLines: nil),
        Sample(name: "one line emoji", text: "Done ✅🚀", maxLines: nil),
        Sample(name: "one line right to left", text: "שלום", maxLines: nil),
        Sample(name: "wrapping", text: String(repeating: long, count: 4), maxLines: nil),
        Sample(name: "wrapping emoji", text: String(repeating: emoji, count: 4), maxLines: nil),
        Sample(name: "wrapping hebrew", text: String(repeating: hebrew, count: 4), maxLines: nil),
        Sample(name: "wrapping arabic", text: String(repeating: arabic, count: 4), maxLines: nil),
        Sample(name: "wrapping mixed", text: String(repeating: mixed, count: 6), maxLines: nil),
        Sample(name: "explicit newlines", text: "First line\nSecond line\nThird line", maxLines: nil),
        Sample(name: "capped 1", text: String(repeating: long, count: 4), maxLines: 1),
        Sample(name: "capped 2 emoji", text: String(repeating: emoji, count: 4), maxLines: 2),
        Sample(name: "capped 3 arabic", text: String(repeating: arabic, count: 4), maxLines: 3),
        Sample(name: "capped 3 hebrew", text: String(repeating: hebrew, count: 6), maxLines: 3),
        Sample(name: "cap above lines", text: "Short", maxLines: 4),
    ]

    struct Run: Equatable, Sendable {
        var measurements: [RichTextMeasurement] = []
        var singleLineWidths: [CGFloat] = []
        var lineHeights: [CGFloat] = []
    }

    /// Every sample in every style at every width, measured by one measurer
    /// created on the calling thread, plus `tw` and `l` for every style.
    static func measureAll() -> (run: Run, onMainThread: Bool) {
        let measurer = RichTextMeasurer()
        var run = Run()
        for style in OccipitalTextStyle.allCases {
            for width in widths {
                for sample in samples {
                    run.measurements.append(measurer.measure(RichTextSpec(text: sample.text, style: style, maxLines: sample.maxLines), width: width))
                }
            }
            for sample in samples {
                run.singleLineWidths.append(measurer.tw(sample.text, style: style))
            }
            run.lineHeights.append(measurer.l(style))
        }
        return (run, Thread.isMainThread)
    }
}

@Suite("Rich text measurement")
struct TextMeasurementTests {
    @MainActor
    @Test(arguments: OccipitalTextStyle.allCases)
    func measuredHeightEqualsDrawnHeight(_ style: OccipitalTextStyle) throws {
        let measurer = RichTextMeasurer()
        let lineHeight = measurer.l(style)
        for width in TextSamples.widths {
            for sample in TextSamples.samples {
                let label = "\(style) \(sample.name) at \(width)"
                let spec = RichTextSpec(text: sample.text, style: style, maxLines: sample.maxLines)
                let t = measurer.t(sample.text, style: style, width: width, maxLines: sample.maxLines)
                let measured = measurer.measure(spec, width: width)
                #expect(t == measured.height, "\(label)")
                #expect(t == CGFloat(measured.lineCount) * lineHeight, "\(label)")
                if let cap = sample.maxLines {
                    #expect(measured.lineCount <= cap, "\(label)")
                } else {
                    #expect(measured.laidOutGlyphCount == measured.totalGlyphCount, "\(label)")
                    #expect(!measured.isTruncated, "\(label)")
                }

                // The frame height comes from t, as a component's box will.
                let view = RichTextView(spec: spec)
                view.frame = CGRect(x: 0, y: 0, width: width, height: t)
                view.layoutIfNeeded()
                let scale = max(1, view.traitCollection.displayScale)
                #expect(comparable(view.measurement, style: style, scale: scale)
                        == comparable(measured, style: style, scale: scale), "\(label)")
                #expect(view.measurement.height == t, "\(label)")
                // Nothing clipped: every line the measurer laid out fits in
                // the box, and no line runs past its edges.
                #expect(view.measurement.laidOutGlyphCount == measured.laidOutGlyphCount, "\(label)")
                #expect(view.measurement.usedRect.minY >= 0, "\(label)")
                #expect(view.measurement.usedRect.maxY <= view.bounds.height, "\(label)")
                #expect(view.measurement.width <= view.bounds.width, "\(label)")

                // A taller box draws the same lines: the height is the text's,
                // not the frame's.
                view.frame.size.height = t + 500
                view.layoutIfNeeded()
                #expect(comparable(view.measurement, style: style, scale: scale)
                        == comparable(measured, style: style, scale: scale), "\(label) in a taller box")
            }
        }

        // The wrapping and capped fixtures must really wrap and really cap,
        // or the comparison above proves less than it claims.
        let narrow = measurer.measure(RichTextSpec(text: TextSamples.samples[3].text, style: style), width: 320)
        #expect(narrow.lineCount > 3)
        let capped = measurer.measure(RichTextSpec(text: TextSamples.samples[3].text, style: style, maxLines: 2), width: 320)
        #expect(capped.lineCount == 2)
        #expect(capped.isTruncated)
        #expect(!narrow.isTruncated)
    }

    private func comparable(_ measurement: RichTextMeasurement, style: OccipitalTextStyle, scale: CGFloat) -> RichTextMeasurement {
        guard style == .serif || style == .serifTitle3 else { return measurement }
        // The system serif can return subpixel width differences between
        // TextKit stacks even when every line and glyph is the same.
        var pixels = measurement
        pixels.width = (pixels.width * scale).rounded() / scale
        pixels.usedRect.size.width = (pixels.usedRect.width * scale).rounded() / scale
        return pixels
    }

    @MainActor
    @Test func drawingRunsInsideTheMeasuredBox() throws {
        let measurer = RichTextMeasurer()
        for sample in TextSamples.samples {
            let spec = RichTextSpec(text: sample.text, style: .body, maxLines: sample.maxLines)
            let height = measurer.t(sample.text, style: .body, width: 320, maxLines: sample.maxLines)
            let view = RichTextView(spec: spec)
            view.frame = CGRect(x: 0, y: 0, width: 320, height: height)
            view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: view.bounds).image { context in
                view.layer.render(in: context.cgContext)
            }
            #expect(image.size == CGSize(width: 320, height: height), "\(sample.name)")
        }
    }

    @MainActor
    @Test(arguments: OccipitalTextStyle.allCases)
    func singleLineWidthHoldsTheTextOnOneLine(_ style: OccipitalTextStyle) {
        let measurer = RichTextMeasurer()
        for text in ["17 passed", "Done ✅🚀", "שלום עולם", "مرحبا بالعالم", "PageLoader.swift"] {
            let width = measurer.tw(text, style: style)
            #expect(width > 0 && width < 1000, "\(style) \(text)")
            let view = RichTextView(spec: RichTextSpec(text: text, style: style))
            view.frame = CGRect(x: 0, y: 0, width: width, height: measurer.l(style))
            view.layoutIfNeeded()
            #expect(view.measurement.lineCount == 1, "\(style) \(text)")
            #expect(view.measurement.laidOutGlyphCount == view.measurement.totalGlyphCount, "\(style) \(text)")
        }
    }

    @Test(arguments: OccipitalTextStyle.allCases)
    func twoLinesAreExactlyTwiceTheLineHeight(_ style: OccipitalTextStyle) {
        let measurer = RichTextMeasurer()
        let lineHeight = measurer.l(style)
        #expect(lineHeight == ceil(RichTextStyleTable.font(for: style).lineHeight))
        #expect(measurer.t("Alpha", style: style, width: 320, maxLines: nil) == lineHeight)
        for text in ["Alpha Beta", "Done ✅ 🚀", "שלום עולם", "مرحبا بالعالم"] {
            // Just narrower than the text's one-line width forces one break.
            let width = measurer.tw(text, style: style) - 1
            let measured = measurer.measure(RichTextSpec(text: text, style: style), width: width)
            #expect(measured.lineCount == 2, "\(style) \(text)")
            #expect(measured.height == 2 * lineHeight, "\(style) \(text)")
        }
        #expect(measurer.t("First\nSecond", style: style, width: 320, maxLines: nil) == 2 * lineHeight)
        #expect(measurer.t(TextSamples.long, style: style, width: 320, maxLines: 2) == 2 * lineHeight)
    }

    @Test func styleTableMatchesTheFixedLayout() {
        let expected: [OccipitalTextStyle: (CGFloat, UIFont.Weight, UIFontDescriptor.SystemDesign)] = [
            .body: (17, .regular, .default), .subheadline: (14, .regular, .default), .footnote: (13, .regular, .default),
            .caption1: (12, .medium, .default), .headline: (17, .semibold, .default), .title2: (22, .semibold, .default),
            .title3: (19, .semibold, .default), .mono: (15, .regular, .monospaced), .monoFootnote: (13, .regular, .monospaced),
            .serif: (16, .medium, .serif), .serifTitle3: (19, .regular, .serif),
        ]
        #expect(Set(expected.keys) == Set(OccipitalTextStyle.allCases))
        for (style, (size, weight, design)) in expected {
            let font = RichTextStyleTable.font(for: style)
            let system = UIFont.systemFont(ofSize: size, weight: weight)
            let reference: UIFont
            switch design {
            case .monospaced: reference = .monospacedSystemFont(ofSize: size, weight: weight)
            case .serif: reference = UIFont(descriptor: system.fontDescriptor.withDesign(.serif)!, size: size)
            default: reference = system
            }
            #expect(font.pointSize == size, "\(style)")
            #expect(font.fontName == reference.fontName, "\(style)")
            #expect(RichTextStyleTable.lineHeight(for: style) == ceil(reference.lineHeight), "\(style)")
        }
        #expect(AgentBoardRow.Font.voice.ui == PaperText.font(19, design: .serif))
        #expect(RichTextStyleTable.layoutVersion == 1)
        #expect(RichTextStyleTable.contentSizeCategory == "large")
        #expect(RichTextSpec(text: "x", style: .body).lineBreakMode == .byWordWrapping)
        #expect(RichTextSpec(text: "x", style: .body, maxLines: 2).lineBreakMode == .byTruncatingTail)
    }

    @Test func emptyAndZeroLineTextsHaveNoHeight() {
        let measurer = RichTextMeasurer()
        #expect(measurer.t("", style: .body, width: 320, maxLines: nil) == 0)
        #expect(measurer.t("Alpha", style: .body, width: 320, maxLines: 0) == 0)
        #expect(measurer.tw("", style: .body) == 0)
        // A measurer reused after an empty text measures normally again.
        #expect(measurer.t("Alpha", style: .body, width: 320, maxLines: nil) == measurer.l(.body))
    }

    @Test func offMainMeasuresExactlyAsOnMain() async {
        let onMain = await MainActor.run { TextSamples.measureAll() }
        let detached = await Task.detached { TextSamples.measureAll() }.value
        let queued = await withCheckedContinuation { continuation in
            DispatchQueue(label: "rich-text-measurement-test").async {
                continuation.resume(returning: TextSamples.measureAll())
            }
        }
        #expect(onMain.onMainThread)
        #expect(!detached.onMainThread)
        #expect(!queued.onMainThread)
        #expect(onMain.run.measurements.count == OccipitalTextStyle.allCases.count * TextSamples.widths.count * TextSamples.samples.count)
        #expect(detached.run == onMain.run)
        #expect(queued.run == onMain.run)
    }
}
