import Observation
import UIKit

extension AlfonChatViewController {
    func updateSummarizerVisibility(forceClosed: Bool = false) {
        let next: MagicContextReads.SessionReference?
        if !forceClosed, chatPageAppeared, isInView, isForeground(), routeIsActive, !chatNotReadable,
           sessionRoute != nil, commandPalette.summarizerCardNeedsState, let subject = commandPalette.subject {
            next = .init(runner: subject.runner, harness: subject.harness, session: subject.session)
        } else {
            next = nil
        }
        guard summarizerReference != next else { return }
        summarizerReference = next
        summarizerReads.show(next)
        // Never keep a previous route's progress or a completion retained by a
        // screen the reader has since closed.
        summarizerState = nil
        commandPalette.updateSummarizer(nil)
    }

    /// Only an open move to another harness gets a line at the end of the chat.
    func updateSummarizerLine() {
        collectionController?.setSummarizerLine(harnessMove?.chatLine)
    }

    func followHarnessMove() {
        harnessMoveObservation += 1
        if let harnessMove { observeHarnessMove(harnessMove, generation: harnessMoveObservation) }
        updateSummarizerLine()
    }

    private func observeHarnessMove(_ model: HarnessMoveModel, generation: Int) {
        withObservationTracking {
            _ = model.chatLine
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.harnessMoveObservation == generation else { return }
                self.observeHarnessMove(model, generation: generation)
                self.updateSummarizerLine()
            }
        }
    }
}
