import UIKit

/// A say diff uses the tool page's hunk renderer, with file headers from the message.
@MainActor
final class TranscriptSpokenDiffPage: UIViewController {
    private let diff: TranscriptSpokenMessage.Diff
    private let artifact: String
    private let client: any ManagementClient
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var status: UIStackView?
    private var loadTask: Task<Void, Never>?
    private var hunks: [String: [ToolDiff.Hunk]]?
    private var hunkViews: [(file: String, container: UIView, height: NSLayoutConstraint)] = []
    private var renderedWidth: CGFloat = 0
    private var hasAppeared = false

    init(diff: TranscriptSpokenMessage.Diff, artifact: String, client: any ManagementClient) {
        self.diff = diff
        self.artifact = artifact
        self.client = client
        super.init(nibName: nil, bundle: nil)
        title = diff.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        let bar = ToolReaderBar.install(in: view, title: diff.title) { [weak self] in self?.dismiss(animated: true) }
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])
        showFetching()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasAppeared else { return }
        hasAppeared = true
        startLoading()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        drawHunks()
    }

    private func startLoading() {
        guard loadTask == nil else { return }
        showFetching()
        let files = diff.files
        loadTask = Task { [weak self, artifact, client] in
            do {
                let data = try await DocumentRead.artifact(id: artifact, client: client)
                guard data.count <= DocumentRead.largestShown else {
                    throw ArtifactReadError.tooLarge(size: data.count)
                }
                guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                let parsed = await Task.detached { TranscriptSpokenDiffPatch.hunks(in: text, files: files) }.value
                guard !Task.isCancelled else { return }
                self?.showFiles(parsed)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error)
            }
            self?.loadTask = nil
        }
    }

    private func showFetching() {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = AgentPagePalette.UIColors.inkSoft
        spinner.startAnimating()
        let message = statusLabel(String(localized: .Chat.diffFetching), font: .preferredFont(forTextStyle: .footnote),
                                  color: AgentPagePalette.UIColors.inkSoft)
        showStatus([spinner, message], spacing: 10)
    }

    private func showFailure(_ error: Error) {
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)))
        icon.tintColor = AgentPagePalette.UIColors.inkFaint
        let message = statusLabel(String(localized: .Chat.diffFailed), font: .systemFont(ofSize: 16, weight: .semibold),
                                  color: AgentPagePalette.UIColors.ink)
        let detail: UILabel? = if error.managementCode == nil {
            statusLabel(error.reasonSentence, font: .preferredFont(forTextStyle: .subheadline),
                        color: AgentPagePalette.UIColors.inkSoft)
        } else { nil }
        var configuration = UIButton.Configuration.filled()
        configuration.title = String(localized: .Chat.diffTryAgain)
        configuration.baseBackgroundColor = AgentPagePalette.UIColors.ink
        configuration.baseForegroundColor = AgentPagePalette.UIColors.paper
        configuration.cornerStyle = .capsule
        let retry = UIButton(configuration: configuration)
        retry.addAction(UIAction { [weak self] _ in self?.startLoading() }, for: .primaryActionTriggered)
        var views: [UIView] = [icon, message]
        if let detail { views.append(detail) }
        showStatus(views + [retry], spacing: 8)
        status?.setCustomSpacing(14, after: detail ?? message)
    }

    private func statusLabel(_ text: String, font: UIFont, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = font
        label.textColor = color
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }

    private func showStatus(_ views: [UIView], spacing: CGFloat) {
        status?.removeFromSuperview()
        scroll.isHidden = true
        let notice = UIStackView(arrangedSubviews: views)
        notice.axis = .vertical
        notice.alignment = .center
        notice.spacing = spacing
        notice.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            notice.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 32),
            notice.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -32),
        ])
        status = notice
    }

    private func showFiles(_ parsed: [String: [ToolDiff.Hunk]]) {
        hunks = parsed
        status?.removeFromSuperview()
        status = nil
        scroll.isHidden = false
        for file in diff.files {
            let section = UIStackView()
            section.axis = .vertical
            section.spacing = 6
            let path = file.from.map { "\($0) → \(file.path)" } ?? file.path
            let header = UILabel()
            header.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
            header.text = (file.from.map { "\(VisibleCodes.breakingAtSlashes($0)) → " } ?? "") + VisibleCodes.breakingAtSlashes(file.path)
            header.accessibilityLabel = path
            header.textColor = AgentPagePalette.UIColors.ink
            header.numberOfLines = 0
            header.lineBreakMode = .byWordWrapping
            header.accessibilityTraits.insert(.header)
            section.addArrangedSubview(header)
            if file.binary {
                let label = UILabel()
                label.font = .preferredFont(forTextStyle: .footnote)
                label.text = String(localized: .Chat.diffBinary)
                label.textColor = AgentPagePalette.UIColors.inkSoft
                section.addArrangedSubview(label)
            } else if parsed[file.path] != nil {
                let container = UIView()
                section.addArrangedSubview(container)
                let height = container.heightAnchor.constraint(equalToConstant: 0)
                height.isActive = true
                hunkViews.append((file.path, container, height))
            }
            stack.addArrangedSubview(section)
        }
        view.setNeedsLayout()
    }

    private func drawHunks() {
        let width = stack.bounds.width
        guard let hunks, width > 0, width != renderedWidth else { return }
        renderedWidth = width
        for (file, container, height) in hunkViews {
            guard let fileHunks = hunks[file] else { continue }
            container.subviews.forEach { $0.removeFromSuperview() }
            let diffView = ToolDiffView(width: width, diff: ToolDiff(parsedHunks: fileHunks))
            container.addSubview(diffView)
            height.constant = diffView.measuredSize.height
        }
    }
}
