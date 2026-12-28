import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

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
