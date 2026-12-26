import Foundation
import Testing
import UIKit
@testable import Alfonso

extension EngineTests {
    /// Nested in the serialized engine suite because measuring with the
    /// phone's text metrics swaps the shared engine's metrics, and the replay
    /// of the language library's recorded call samples (EngineVectorTests)
    /// needs the fixed metrics in place.
    @Suite("Rich reply components")
    @MainActor
    struct ComponentsTests {
        /// Places `view` at its measured size in a plain container and lays
        /// it out, as a transcript cell would.
        private func laidOut(_ view: RichComponentView) -> UIView {
            let container = UIView(frame: CGRect(x: 0, y: 0, width: view.measuredSize.width + 40, height: view.measuredSize.height + 40))
            view.frame = CGRect(origin: CGPoint(x: 20, y: 20), size: view.measuredSize)
            container.addSubview(view)
            container.layoutIfNeeded()
            return container
        }

        private func checkDrawnInsideBox(_ view: RichComponentView, label: String, ready: Bool) {
            for text in ComponentSamples.textViews(in: view) {
                let frame = text.convert(text.bounds, to: view)
                #expect(text.measurement.height <= text.frame.height, "\(label): \(text.spec.text) used \(text.measurement.height) of \(text.frame.height)")
                #expect(view.bounds.insetBy(dx: -0.001, dy: -0.001).contains(frame), "\(label): \(text.spec.text) at \(frame) outside \(view.bounds)")
                // Diagnostic codes are for the agent; a person never sees one.
                #expect(text.spec.text.range(of: #"\b[EW]_[A-Z]"#, options: .regularExpression) == nil, "\(label) shows a code: \(text.spec.text)")
                guard ready, !text.spec.text.isEmpty else { continue }
                // A ready component draws its text whole: laid out with no
                // height limit at the same width, it gives the same lines,
                // and the box leaves it less than a point of slack.
                let free = RichComponentView.measurer.measure(text.spec, width: text.frame.width)
                #expect(text.measurement == free, "\(label): \(text.spec.text) was cut by its box")
                let slack = text.frame.height - free.height
                #expect(slack >= 0 && slack < 1, "\(label): \(text.spec.text) has \(slack) pt of slack")
            }
        }

        @Test func heightEqualsDrawnForEveryComponentAndState() async throws {
            try await ComponentSamples.withRichMetrics {
                for sample in ComponentSamples.cases {
                    for width in ComponentSamples.heightWidths {
                        let measured = try await ComponentSamples.measure(sample, width: width)
                        #expect(measured.box.size.width <= width, "\(sample.name) at \(width)")
                        if !measured.component.isInline {
                            #expect(measured.box.size.width == width, "\(sample.name) at \(width)")
                        }
                        // The explained code from `all`, plus one with no
                        // explanation, which gets only the generic sentence.
                        for state in RichComponentState.all + [.error(code: "E_TYPE")] {
                            let label = "\(sample.name) \(state) at \(width)"
                            let view = measured.view(state: state)
                            _ = laidOut(view)
                            #expect(view.frame.size == measured.box.size, "\(label)")
                            #expect(view.clipsToBounds, "\(label)")
                            checkDrawnInsideBox(view, label: label, ready: state == .ready)
                        }
                    }
                }
            }
        }

        @Test func errorWordingNamesTheComponentAndHidesTheCode() {
            #expect(RichStateWording.noun("LinkCard") == "link card")
            #expect(RichStateWording.couldNotShow("LinkCard") == "Couldn't show this link card")
            #expect(RichComponent.errorCell(component: "LinkCard", code: "E_PROP_TYPE").textForm() == "[link card couldn't be shown]")
            #expect(RichStateWording.explanation(code: "E_RENDER_LIMIT") == "Too much data to show here")
            #expect(RichStateWording.explanation(code: "E_TYPE") == nil)
        }

        /// Data the phone hasn't loaded reads as not loaded, never as zero,
        /// matching the shared library's plain text.
        @Test func unloadedMapAndChartDataReadAsNotLoaded() throws {
            func component(_ json: String) throws -> RichComponent {
                let node = try #require(RichJSON.parse(json))
                return try #require(RichComponent(node: node))
            }
            let map = try component(#"{"c":"Map","p":{"places":{"snapshot":{"state":"unresolved"}}}}"#)
            #expect(map.textForm() == "[map: places not loaded]")
            let unread = try component(#"{"c":"Chart","p":{"kind":"bar","data":{"snapshot":{"state":"held"}}}}"#)
            #expect(unread.textForm() == "[chart: bar, points not loaded]")
            let read = try component(#"{"c":"Chart","p":{"kind":"bar","data":{"snapshot":{"value":[{"y":1},{"y":2},{"y":3}]}}}}"#)
            #expect(read.textForm() == "[chart: bar, 3 points]")
        }

        /// The callout's prose children sit in exactly the height the prose
        /// path measured for them at the callout's content width.
        @Test func calloutProseFillsItsMeasuredHeight() async throws {
            try await ComponentSamples.withRichMetrics {
                let sample = try #require(ComponentSamples.cases.first { $0.prose != nil })
                for width in ComponentSamples.heightWidths {
                    let measured = try await ComponentSamples.measure(sample, width: width)
                    let view = measured.view(state: .ready)
                    _ = laidOut(view)
                    let prose = try #require(view.subviews.first { $0 is AgentTurnBodyView })
                    let proseHeight = AgentTurnBodyView.height(for: ComponentSamples.calloutProse, width: RichCalloutView.contentWidth(width))
                    #expect(prose.frame.width == RichCalloutView.contentWidth(width))
                    #expect(prose.frame.height == ceil(proseHeight), "at \(width)")
                    #expect(prose.frame.maxY == view.bounds.height - RichLayout.calloutPad, "at \(width)")
                }
            }
        }

        /// A component whose data arrives late keeps its box: the library
        /// measures every late state to the same size, and the view keeps
        /// its frame as its state moves from loading to unavailable or error.
        @Test func lateDataKeepsTheFrame() async throws {
            let late: [(name: String, node: (String) -> String)] = [
                ("image", { #"{"c":"Image","p":{"image":\#($0),"caption":"Before and after"},"k":[]}"# }),
                ("map", { #"{"c":"Map","p":{"places":\#($0),"aspect":"4:3"},"k":[]}"# }),
                ("chart", { #"{"c":"Chart","p":{"kind":"line","data":\#($0),"x":"day","y":"runs"},"k":[]}"# }),
                ("citation", { #"{"c":"Citation","p":{"source":\#($0)},"k":[]}"# }),
                ("referencechip", { #"{"c":"ReferenceChip","p":{"label":"output of bash","source":\#($0)},"k":[]}"# }),
            ]
            let snapshots: [(String, RichComponentState)] = [
                (#"{"snapshot":{"record_id":"7","state":"loading"}}"#, .loading),
                (#"{"snapshot":{"record_id":"7","state":"held"}}"#, .held),
                (#"{"snapshot":{"record_id":"7","state":"unavailable"}}"#, .unavailable),
                (#"{"snapshot":{"record_id":"7","state":"resolved","value":{"error":"E_TYPE"}}}"#, .error(code: "E_TYPE")),
            ]
            try await ComponentSamples.withRichMetrics {
                for component in late {
                    for width in ComponentSamples.heightWidths {
                        var boxes: [RichMeasuredBox] = []
                        for (value, state) in snapshots {
                            let sample = ComponentSamples.Case(name: component.name, tree: ComponentSamples.tree(component.node(value)))
                            let measured = try await ComponentSamples.measure(sample, width: width)
                            #expect(measured.box.state == state, "\(component.name) \(state.name) at \(width)")
                            boxes.append(measured.box)
                        }
                        #expect(Set(boxes.map { "\($0.size)" }).count == 1, "\(component.name) at \(width): \(boxes)")

                        let first = ComponentSamples.Case(name: component.name, tree: ComponentSamples.tree(component.node(snapshots[0].0)))
                        let measured = try await ComponentSamples.measure(first, width: width)
                        let view = measured.view(state: .loading)
                        let container = laidOut(view)
                        let committed = view.frame
                        for state in [RichComponentState.unavailable, .error(code: "E_TYPE"), .held, .over] {
                            view.state = state
                            container.layoutIfNeeded()
                            #expect(view.frame == committed, "\(component.name) \(state.name) at \(width)")
                            checkDrawnInsideBox(view, label: "\(component.name) late \(state.name) at \(width)", ready: false)
                        }
                    }
                }
            }
        }

        /// The comparer can fail: a one-point shift of a drawn edge is caught,
        /// and the same drawing twice is not.
        @Test func snapshotComparerSeesAMovedEdge() throws {
            func drawing(offset: CGFloat) -> CGImage {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                return UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40), format: format).image { context in
                    UIColor.white.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
                    UIColor.black.setFill()
                    context.fill(CGRect(x: 10 + offset, y: 10, width: 20, height: 20))
                }.cgImage!
            }
            #expect(ComponentSnapshots.compare(drawing(offset: 0), drawing(offset: 0)).matches)
            #expect(!ComponentSnapshots.compare(drawing(offset: 0), drawing(offset: 1)).matches)
        }

        /// Every component in every state at 320 and 393 points, light on the
        /// left and dark on the right, against the committed references.
        @Test func snapshotsMatchTheCommittedReferences() async throws {
            try await ComponentSamples.withRichMetrics {
                for sample in ComponentSamples.cases {
                    for width in ComponentSamples.snapshotWidths {
                        let measured = try await ComponentSamples.measure(sample, width: width)
                        var rows: [[UIImage]] = []
                        for state in RichComponentState.all {
                            rows.append([UIUserInterfaceStyle.light, .dark].map { (style: UIUserInterfaceStyle) -> UIImage in
                                ComponentSnapshots.render(measured.view(state: state), style: style, margin: 8, scale: 1)
                            })
                        }
                        try ComponentSnapshots.assertMatches(ComponentSnapshots.grid(rows, scale: 1), named: "\(sample.name)-\(Int(width))")
                    }
                }
            }
        }

        @Test func writesReviewRenders() async throws {
            try await ComponentSamples.withRichMetrics {
                for sample in ComponentSamples.cases {
                    var rows: [[UIImage]] = []
                    for width in ComponentSamples.snapshotWidths {
                        let measured = try await ComponentSamples.measure(sample, width: width)
                        for state in RichComponentState.all {
                            let caption = "\(sample.name) · \(state.name) · W \(Int(width)) pt · \(Int(measured.box.size.width))×\(Int(measured.box.size.height))"
                            rows.append([UIUserInterfaceStyle.light, .dark].map { ComponentReview.label(caption, width: width + 32, style: $0) })
                            rows.append([UIUserInterfaceStyle.light, .dark].map { (style: UIUserInterfaceStyle) -> UIImage in
                                ComponentSnapshots.render(measured.view(state: state), style: style, margin: 16, scale: 3)
                            })
                        }
                    }
                    try ComponentSnapshots.writeReview(ComponentSnapshots.grid(rows, scale: 3, gap: 0), named: sample.name)
                }
                try ComponentSnapshots.writeReview(try await ComponentReview.tones(), named: "tones")
                try ComponentSnapshots.writeReview(try await ComponentReview.reply(), named: "reply")
            }
        }
    }
}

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
