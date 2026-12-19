import AppKit

final class FeedbackWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    private let permissions: PermissionState
    private let settings: HeliarcSettings
    private let onClose: () -> Void

    private(set) var isSubmitting = false
    private var submittedIssue: FeedbackIssue?

    private let rootStack = NSStackView()
    private let formStack = NSStackView()
    private let submittedStack = NSStackView()

    private let categoryControl = NSSegmentedControl(labels: FeedbackCategory.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
    private let promptLabel = NSTextField(labelWithString: "What happened, and what did you expect?")
    private let textView = NSTextView()
    private let systemInfoToggle = NSButton(checkboxWithTitle: "Include app and system information", target: nil, action: nil)
    private let diagnosticsToggle = NSButton(checkboxWithTitle: "Include diagnostics", target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let sendButton = NSButton(title: "Send", target: nil, action: nil)
    private let submittedTitleLabel = NSTextField(wrappingLabelWithString: "")

    init(
        permissions: PermissionState,
        settings: HeliarcSettings,
        onClose: @escaping () -> Void
    ) {
        self.permissions = permissions
        self.settings = settings
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Heliarc feedback"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        buildUI()
        updateSendEnabled()
        window.layoutIfNeeded()
        fitWindowHeight()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A feedback send in flight keeps its window open so it can't be sent twice or lose its result.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !isSubmitting
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    private func buildUI() {
        let root = NSView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            root.widthAnchor.constraint(equalToConstant: 480),
        ])

        let heading = NSTextField(labelWithString: "Send feedback")
        heading.font = .systemFont(ofSize: 20, weight: .bold)
        rootStack.addArrangedSubview(heading)

        // Form stack
        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 12
        formStack.translatesAutoresizingMaskIntoConstraints = false

        categoryControl.selectedSegment = 0
        categoryControl.target = self
        categoryControl.action = #selector(categoryChanged)
        formStack.addArrangedSubview(categoryControl)
        categoryControl.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true

        promptLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        formStack.addArrangedSubview(promptLabel)

        // Text editor inside a dynamic-appearance bordered box
        let editorBox = BorderedEditorBox()
        editorBox.translatesAutoresizingMaskIntoConstraints = false

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.minSize = NSSize(width: 0, height: 148)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        scrollView.documentView = textView

        editorBox.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: editorBox.topAnchor, constant: 2),
            scrollView.leadingAnchor.constraint(equalTo: editorBox.leadingAnchor, constant: 2),
            scrollView.trailingAnchor.constraint(equalTo: editorBox.trailingAnchor, constant: -2),
            scrollView.bottomAnchor.constraint(equalTo: editorBox.bottomAnchor, constant: -2),
        ])

        formStack.addArrangedSubview(editorBox)
        NSLayoutConstraint.activate([
            editorBox.widthAnchor.constraint(equalTo: formStack.widthAnchor),
            editorBox.heightAnchor.constraint(equalToConstant: 160),
        ])

        // Checkboxes
        systemInfoToggle.state = .on
        formStack.addArrangedSubview(makeOptionView(
            toggle: systemInfoToggle,
            detail: "Heliarc, Helium and macOS versions, and chip type."
        ))

        diagnosticsToggle.state = .off
        formStack.addArrangedSubview(makeOptionView(
            toggle: diagnosticsToggle,
            detail: "Uploads a ZIP with Heliarc's log from this run, permission and settings status, and up to three recent Heliarc crash reports. The public issue links to it for 30 days. It has no tab titles, URLs, or browsing history, but macOS crash reports can contain device identifiers and system details."
        ))

        let warningIcon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSImage())
        warningIcon.contentTintColor = .secondaryLabelColor
        warningIcon.translatesAutoresizingMaskIntoConstraints = false
        warningIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        let warningText = NSTextField(wrappingLabelWithString: "Your feedback is posted publicly in the Heliarc GitHub repository. Don't include personal information.")
        warningText.font = .systemFont(ofSize: 11)
        warningText.textColor = .secondaryLabelColor
        let warningRow = NSStackView(views: [warningIcon, warningText])
        warningRow.orientation = .horizontal
        warningRow.alignment = .top
        warningRow.spacing = 6
        formStack.addArrangedSubview(warningRow)
        warningRow.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        formStack.addArrangedSubview(errorLabel)

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"
        sendButton.target = self
        sendButton.action = #selector(sendTapped)
        sendButton.keyEquivalent = "\r"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [spacer, cancelButton, sendButton])
        actions.orientation = .horizontal
        actions.spacing = 8
        formStack.addArrangedSubview(actions)
        actions.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true

        rootStack.addArrangedSubview(formStack)
        formStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Submitted stack
        submittedStack.orientation = .vertical
        submittedStack.alignment = .leading
        submittedStack.spacing = 14
        submittedStack.isHidden = true
        submittedStack.translatesAutoresizingMaskIntoConstraints = false

        let checkIcon = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        checkIcon.contentTintColor = .systemGreen
        submittedTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let submittedRow = NSStackView(views: [checkIcon, submittedTitleLabel])
        submittedRow.orientation = .horizontal
        submittedRow.alignment = .centerY
        submittedRow.spacing = 6
        submittedStack.addArrangedSubview(submittedRow)

        let followLabel = NSTextField(wrappingLabelWithString: "The issue is public, so you can follow it on GitHub without signing in.")
        followLabel.textColor = .secondaryLabelColor
        submittedStack.addArrangedSubview(followLabel)

        let viewButton = NSButton(title: "View on GitHub", target: self, action: #selector(viewOnGitHubTapped))
        let doneButton = NSButton(title: "Done", target: self, action: #selector(cancelTapped))
        doneButton.keyEquivalent = "\r"
        let spacer2 = NSView()
        spacer2.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let doneRow = NSStackView(views: [spacer2, viewButton, doneButton])
        doneRow.orientation = .horizontal
        doneRow.spacing = 8
        submittedStack.addArrangedSubview(doneRow)
        doneRow.widthAnchor.constraint(equalTo: submittedStack.widthAnchor).isActive = true

        rootStack.addArrangedSubview(submittedStack)
        submittedStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        window?.contentView = root
    }

    private func makeOptionView(toggle: NSButton, detail: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: detail)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [toggle, label])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 20).isActive = true
        return stack
    }

    private var selectedCategory: FeedbackCategory {
        let all = FeedbackCategory.allCases
        let idx = categoryControl.selectedSegment
        return all.indices.contains(idx) ? all[idx] : .bug
    }

    private var canSubmit: Bool {
        !isSubmitting && textView.string.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10
    }

    func textDidChange(_ notification: Notification) {
        updateSendEnabled()
    }

    private func updateSendEnabled() {
        sendButton.isEnabled = canSubmit
    }

    private func setFormEnabled(_ enabled: Bool) {
        categoryControl.isEnabled = enabled
        textView.isEditable = enabled
        systemInfoToggle.isEnabled = enabled
        diagnosticsToggle.isEnabled = enabled
        cancelButton.isEnabled = enabled
        sendButton.title = enabled ? "Send" : "Sending…"
        sendButton.isEnabled = enabled && canSubmit
    }

    private func fitWindowHeight() {
        guard let window, let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fitting = contentView.fittingSize
        let currentFrame = window.frame
        let frameSize = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 480, height: fitting.height)).size
        if abs(currentFrame.height - frameSize.height) > 1 {
            let newOriginY = currentFrame.maxY - frameSize.height
            window.setFrame(NSRect(x: currentFrame.origin.x, y: newOriginY, width: frameSize.width, height: frameSize.height), display: true)
        }
    }

    @objc private func categoryChanged() {
        promptLabel.stringValue = selectedCategory == .bug
            ? "What happened, and what did you expect?"
            : "What would you like to tell us?"
    }

    @objc private func cancelTapped() {
        window?.close()
    }

    @objc private func viewOnGitHubTapped() {
        if let url = submittedIssue?.issueURL {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func sendTapped() {
        guard canSubmit else { return }
        isSubmitting = true
        errorLabel.isHidden = true
        setFormEnabled(false)

        let category = selectedCategory
        let message = textView.string
        let includeSystemInfo = systemInfoToggle.state == .on
        let includeDiagnostics = diagnosticsToggle.state == .on
        let summary = diagnosticsSummary()

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isSubmitting = false
                if self.submittedIssue == nil {
                    self.setFormEnabled(true)
                }
            }
            do {
                let archive = includeDiagnostics ? try await DiagnosticsService.createArchive(summary: summary) : nil
                defer { if let archive { try? FileManager.default.removeItem(at: archive) } }
                let issue = try await FeedbackService().submit(
                    category: category,
                    message: message,
                    includeSystemInformation: includeSystemInfo,
                    diagnosticsArchiveURL: archive
                )
                self.submittedIssue = issue
                self.submittedTitleLabel.stringValue = "Thanks! Your feedback is issue #\(issue.issueNumber)."
                self.formStack.isHidden = true
                self.submittedStack.isHidden = false
                self.fitWindowHeight()
            } catch {
                self.errorLabel.stringValue = error.localizedDescription
                self.errorLabel.isHidden = false
                self.fitWindowHeight()
            }
        }
    }

    private func diagnosticsSummary() -> String {
        let metadata = FeedbackMetadata.current
        return """
        Heliarc: \(metadata.appVersion) (build \(metadata.build))
        Helium: \(metadata.heliumVersion ?? "not found")
        macOS: \(metadata.macOSVersion) (\(metadata.architecture))

        Accessibility: \(permissions.accessibility ? "allowed" : "not allowed")
        Screen Recording: \(permissions.screenRecording ? "allowed" : "not allowed")
        Helium Automation: \(permissions.automationMessage)

        Switch tabs shortcut: \(settings.tabSwitch?.displayString ?? "disabled")
        Maximum recent tabs: \(settings.maxRecentTabs)
        Tab switching animation: \(settings.animateSelection ? "on" : "off")
        Menu bar icon: \(settings.showMenuBarIcon ? "shown" : "hidden")
        Launch at login: \(settings.launchAtLogin ? "on" : "off")
        """
    }
}

private final class BorderedEditorBox: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.secondaryLabelColor.withAlphaComponent(0.06).cgColor
        layer?.borderColor = NSColor.secondaryLabelColor.withAlphaComponent(0.22).cgColor
    }
}
