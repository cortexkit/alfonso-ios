import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Review sheets that look like the chat: paper, the chat's 16 pt margins
/// and real reply text.
@MainActor
enum ComponentReview {
    static let screenWidth: CGFloat = 393
    static let margin = TranscriptRowView.horizontalPadding

    static func label(_ text: String, width: CGFloat, style: UIUserInterfaceStyle) -> UIImage {
        let traits = UITraitCollection(userInterfaceStyle: style)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: 26), format: format).image { context in
            AgentPagePalette.UIColors.paper.resolvedColor(with: traits).setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: 26))
            (text as NSString).draw(at: CGPoint(x: margin, y: 10), withAttributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: AgentPagePalette.UIColors.inkFaint.resolvedColor(with: traits),
            ])
        }
    }

    /// The tones Badges and Callouts share, in both forms, then Styled in
    /// every tone including muted, to judge the palette's new info and
    /// warning colours against the old ones.
    static func tones() async throws -> UIImage {
        let width = screenWidth - 2 * margin
        var rows: [[UIImage]] = []
        for tone in ["neutral", "info", "success", "warning", "danger"] {
            let badge = ComponentSamples.Case(name: "badge", tree: ComponentSamples.tree(#"{"c":"Badge","p":{"tone":"\#(tone)"},"k":[{"t":"\#(tone)"}]}"#))
            let callout = ComponentSamples.Case(name: "callout", tree: ComponentSamples.tree(#"{"c":"Callout","p":{"tone":"\#(tone)","title":"A \#(tone) callout","description":"Its rule and icon take the tone; the text stays in the chat's ink."},"k":[]}"#))
            let measuredBadge = try await ComponentSamples.measure(badge, width: width)
            let measuredCallout = try await ComponentSamples.measure(callout, width: width)
            rows.append([UIUserInterfaceStyle.light, .dark].map { (style: UIUserInterfaceStyle) -> UIImage in
                let column = UIView(frame: CGRect(x: 0, y: 0, width: width, height: measuredBadge.box.size.height + 8 + measuredCallout.box.size.height))
                let badgeView = measuredBadge.view(state: .ready)
                badgeView.frame = CGRect(origin: .zero, size: measuredBadge.box.size)
                let calloutView = measuredCallout.view(state: .ready)
                calloutView.frame = CGRect(origin: CGPoint(x: 0, y: measuredBadge.box.size.height + 8), size: measuredCallout.box.size)
                column.addSubview(badgeView)
                column.addSubview(calloutView)
                return ComponentSnapshots.render(column, style: style, margin: margin, scale: 3)
            })
        }
        let styled = ["neutral", "info", "success", "warning", "danger", "muted"].map { tone in
            ComponentSamples.Case(name: "styled", tree: ComponentSamples.tree(#"{"c":"Styled","p":{"tone":"\#(tone)"},"k":[{"t":"Styled text in the \#(tone) tone."}]}"#), styled: true)
        }
        var styledRow: [UIImage] = []
        for style in [UIUserInterfaceStyle.light, .dark] {
            var y: CGFloat = 0
            let column = UIView(frame: .zero)
            for sample in styled {
                let measured = try await ComponentSamples.measure(sample, width: width)
                let view = measured.view(state: .ready)
                view.frame = CGRect(origin: CGPoint(x: 0, y: y), size: measured.box.size)
                column.addSubview(view)
                y += measured.box.size.height + 4
            }
            column.frame = CGRect(x: 0, y: 0, width: width, height: y)
            styledRow.append(ComponentSnapshots.render(column, style: style, margin: margin, scale: 3))
        }
        rows.append(styledRow)
        return ComponentSnapshots.grid(rows, scale: 3)
    }

    /// A realistic reply: prose with inline badges, a callout with Markdown
    /// children, a chart and a link card, separated by the medium gap, as a
    /// rich reply row will compose them.
    static func reply() async throws -> UIImage {
        let width = screenWidth - 2 * margin
        let badges = [
            ComponentSamples.Case(name: "badge", tree: ComponentSamples.tree(#"{"c":"Badge","p":{"tone":"danger"},"k":[{"t":"1 failed"}]}"#)),
            ComponentSamples.Case(name: "badge", tree: ComponentSamples.tree(#"{"c":"Badge","p":{"tone":"success"},"k":[{"t":"17 passed"}]}"#)),
        ]
        let callout = ComponentSamples.Case(
            name: "callout", tree: ComponentSamples.tree(#"{"c":"Callout","p":{"tone":"warning","title":"testPaging failed"},"k":[]}"#),
            prose: "The second page came back empty after its cursor expired. The fix is in `PageLoader.swift`: the cursor is now refreshed before the request."
        )
        let chart = try #require(ComponentSamples.cases.first { $0.name == "chart" })
        let link = ComponentSamples.cases.first { $0.name == "linkcard" }!
        var measuredBadges: [ComponentSamples.Measured] = []
        for badge in badges { measuredBadges.append(try await ComponentSamples.measure(badge, width: width)) }
        let measuredCallout = try await ComponentSamples.measure(callout, width: width)
        let measuredChart = try await ComponentSamples.measure(chart, width: width)
        let measuredLink = try await ComponentSamples.measure(link, width: width)

        var images: [UIImage] = []
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let column = UIView()
            var y: CGFloat = 0
            func place(_ view: UIView, height: CGFloat) {
                view.frame = CGRect(x: 0, y: y, width: view is RichChipView ? view.frame.width : width, height: height)
                column.addSubview(view)
                y += height + RichLayout.gapM
            }
            func prose(_ markdown: String) {
                let body = AgentTurnBodyView()
                body.render(text: markdown)
                place(body, height: ceil(AgentTurnBodyView.height(for: markdown, width: width)))
            }

            // Prose with the badges inline, as fixed-size attachments.
            let font = UIFont.systemFont(ofSize: 16)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            let line = NSMutableAttributedString(string: "The test run finished with one failure. ", attributes: [
                .font: font, .paragraphStyle: paragraph, .foregroundColor: AgentPagePalette.UIColors.ink.resolvedColor(with: traits),
            ])
            for (index, measured) in measuredBadges.enumerated() {
                let chip = ComponentSnapshots.render(measured.view(state: .ready), style: style, margin: 0, scale: 3)
                let attachment = NSTextAttachment(image: chip)
                attachment.bounds = CGRect(x: 0, y: (font.capHeight - measured.box.size.height) / 2, width: measured.box.size.width, height: measured.box.size.height)
                line.append(NSAttributedString(attachment: attachment))
                if index == 0 { line.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            }
            let label = UILabel()
            label.numberOfLines = 0
            label.attributedText = line
            place(label, height: ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))

            let calloutView = measuredCallout.view(state: .ready)
            place(calloutView, height: measuredCallout.box.size.height)
            prose("Here is how long each suite took.")
            place(measuredChart.view(state: .ready), height: measuredChart.box.size.height)
            prose("The café menu you asked about:")
            place(measuredLink.view(state: .ready), height: measuredLink.box.size.height)
            column.frame = CGRect(x: 0, y: 0, width: width, height: y - RichLayout.gapM)
            images.append(ComponentSnapshots.render(column, style: style, margin: margin, scale: 3))
        }
        return ComponentSnapshots.grid([images], scale: 3)
    }
}
