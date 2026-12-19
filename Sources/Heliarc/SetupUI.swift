import AppKit

final class PermissionState {
    var accessibility = AXIsProcessTrusted() { didSet { if accessibility != oldValue { notify() } } }
    var automationMessage = "Checking Helium…" { didSet { if automationMessage != oldValue { notify() } } }
    var automationReady = false { didSet { if automationReady != oldValue { notify() } } }
    var automationDenied = false { didSet { if automationDenied != oldValue { notify() } } }
    var automationWaitingForAccessibility = !AXIsProcessTrusted() { didSet { if automationWaitingForAccessibility != oldValue { notify() } } }
    var screenRecording = CGPreflightScreenCaptureAccess() { didSet { if screenRecording != oldValue { notify() } } }
    var screenRecordingPreviouslyRequested = UserDefaults.standard.bool(forKey: HeliarcController.screenRecordingRequestedKey) {
        didSet { if screenRecordingPreviouslyRequested != oldValue { notify() } }
    }

    private var observers: [UUID: () -> Void] = [:]

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    func removeObserver(_ token: UUID) {
        observers.removeValue(forKey: token)
    }

    private func notify() {
        for handler in observers.values { handler() }
    }
}

final class SetupWindowController: NSWindowController, NSWindowDelegate {
    private let permissions: PermissionState
    private let settings: HeliarcSettings
    private let updateService: UpdateService
    private let onRequestAccessibility: () -> Void
    private let onRetryAutomation: () -> Void
    private let onRequestScreenRecording: () -> Void
    private let onRefreshOnActivate: () -> Void
    private let onResetFaviconCache: () -> Void
    private let onSendFeedback: () -> Void
    private let onClose: () -> Void

    private var permToken: UUID?
    private var settingsToken: UUID?
    private var updateToken: UUID?
    private var activationObserver: NSObjectProtocol?

    private let accessibilityRow = PermissionRowView(title: "Accessibility", buttonTitle: "Allow")
    private let screenRecordingRow = PermissionRowView(title: "Screen Recording", buttonTitle: "Allow")
    private let automationRow = PermissionRowView(title: "Helium Automation", buttonTitle: "Retry")

    private let shortcutRecorder = ShortcutRecorderNSView()
    private let maxTabsPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let animateToggle = NSButton(checkboxWithTitle: "Animate tab switching", target: nil, action: nil)
    private let menuBarToggle = NSButton(checkboxWithTitle: "Show Heliarc in menu bar", target: nil, action: nil)
    private let menuBarHiddenHint = NSTextField(wrappingLabelWithString: "Heliarc keeps running. Open it again from Applications to return to this window.")
    private let loginToggle = NSButton(checkboxWithTitle: "Launch Heliarc at login", target: nil, action: nil)
    private let loginApprovalRow = NSStackView()
    private let loginErrorLabel = NSTextField(wrappingLabelWithString: "")

    private let autoCheckToggle = NSButton(checkboxWithTitle: "Automatically check for updates", target: nil, action: nil)
    private let autoDownloadToggle = NSButton(checkboxWithTitle: "Automatically download and install updates", target: nil, action: nil)
    private let checkUpdatesButton = NSButton(title: "Check for updates…", target: nil, action: nil)

    private let advancedToggle = NSButton()
    private let advancedContainer = NSStackView()
    private let footerHint = NSTextField(wrappingLabelWithString: "")

    init(
        permissions: PermissionState,
        settings: HeliarcSettings,
        updateService: UpdateService,
        requestAccessibility: @escaping () -> Void,
        retryAutomation: @escaping () -> Void,
        requestScreenRecording: @escaping () -> Void,
        refreshOnActivate: @escaping () -> Void,
        resetFaviconCache: @escaping () -> Void,
        sendFeedback: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.permissions = permissions
        self.settings = settings
        self.updateService = updateService
        self.onRequestAccessibility = requestAccessibility
        self.onRetryAutomation = retryAutomation
        self.onRequestScreenRecording = requestScreenRecording
        self.onRefreshOnActivate = refreshOnActivate
        self.onResetFaviconCache = resetFaviconCache
        self.onSendFeedback = sendFeedback
        self.onClose = onClose

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 620),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Heliarc setup"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        buildUI()
        refresh()
        window.layoutIfNeeded()
        fitWindowHeight()
        window.center()

        permToken = permissions.addObserver { [weak self] in self?.refresh() }
        settingsToken = settings.addObserver { [weak self] in self?.refresh() }
        updateToken = updateService.addObserver { [weak self] in self?.refresh() }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.onRefreshOnActivate()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let permToken { permissions.removeObserver(permToken) }
        if let settingsToken { settings.removeObserver(settingsToken) }
        if let updateToken { updateService.removeObserver(updateToken) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onRefreshOnActivate()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    private func buildUI() {
        let root = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            root.widthAnchor.constraint(equalToConstant: 500),
        ])

        // Header
        let logoView = NSImageView(image: HeliarcAssets.renderLogo(size: 44))
        logoView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logoView.widthAnchor.constraint(equalToConstant: 44),
            logoView.heightAnchor.constraint(equalToConstant: 44),
        ])
        let titleLabel = NSTextField(labelWithString: "Heliarc")
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        let subtitleLabel = NSTextField(labelWithString: "A native Ctrl-Tab switcher for Helium")
        subtitleLabel.textColor = .secondaryLabelColor
        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        let header = NSStackView(views: [logoView, titleStack])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 12
        stack.addArrangedSubview(header)

        // Permissions
        accessibilityRow.onAction = onRequestAccessibility
        screenRecordingRow.onAction = onRequestScreenRecording
        automationRow.onAction = onRetryAutomation
        for row in [accessibilityRow, screenRecordingRow, automationRow] {
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // Settings card
        let card = RoundedBoxView()
        card.translatesAutoresizingMaskIntoConstraints = false
        let settingsStack = NSStackView()
        settingsStack.orientation = .vertical
        settingsStack.alignment = .leading
        settingsStack.spacing = 10
        settingsStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(settingsStack)
        NSLayoutConstraint.activate([
            settingsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            settingsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            settingsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            settingsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])

        let sectionHeading = NSTextField(labelWithString: "Switcher settings")
        sectionHeading.font = .systemFont(ofSize: 13, weight: .semibold)
        settingsStack.addArrangedSubview(sectionHeading)

        // Shortcut row
        shortcutRecorder.translatesAutoresizingMaskIntoConstraints = false
        shortcutRecorder.onRecorded = { [weak self] shortcut in
            self?.settings.tabSwitch = shortcut
        }
        NSLayoutConstraint.activate([
            shortcutRecorder.widthAnchor.constraint(equalToConstant: 130),
            shortcutRecorder.heightAnchor.constraint(equalToConstant: 30),
        ])
        let clearShortcut = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Disable shortcut") ?? NSImage(), target: self, action: #selector(clearShortcutTapped))
        clearShortcut.isBordered = false
        clearShortcut.contentTintColor = .secondaryLabelColor
        clearShortcut.toolTip = "Disable shortcut"
        let shortcutRow = makeKeyValueRow(label: "Switch tabs", trailing: [shortcutRecorder, clearShortcut])
        settingsStack.addArrangedSubview(shortcutRow)
        shortcutRow.widthAnchor.constraint(equalTo: settingsStack.widthAnchor).isActive = true

        // Max recent tabs
        for count in 2...10 {
            maxTabsPopup.addItem(withTitle: "\(count)")
            maxTabsPopup.lastItem?.tag = count
        }
        maxTabsPopup.target = self
        maxTabsPopup.action = #selector(maxTabsChanged)
        maxTabsPopup.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let maxTabsRow = makeKeyValueRow(label: "Maximum recent tabs", trailing: [maxTabsPopup])
        settingsStack.addArrangedSubview(maxTabsRow)
        maxTabsRow.widthAnchor.constraint(equalTo: settingsStack.widthAnchor).isActive = true

        // Toggles
        animateToggle.target = self
        animateToggle.action = #selector(animateToggled)
        settingsStack.addArrangedSubview(animateToggle)

        menuBarToggle.target = self
        menuBarToggle.action = #selector(menuBarToggled)
        settingsStack.addArrangedSubview(menuBarToggle)

        menuBarHiddenHint.font = .systemFont(ofSize: 11)
        menuBarHiddenHint.textColor = .secondaryLabelColor
        settingsStack.addArrangedSubview(menuBarHiddenHint)

        loginToggle.target = self
        loginToggle.action = #selector(loginToggled)
        settingsStack.addArrangedSubview(loginToggle)

        let approvalLabel = NSTextField(wrappingLabelWithString: "macOS needs your approval before Heliarc can launch at login.")
        approvalLabel.font = .systemFont(ofSize: 11)
        approvalLabel.textColor = .secondaryLabelColor
        let openLoginBtn = NSButton(title: "Open Login Items", target: self, action: #selector(openLoginItemsTapped))
        openLoginBtn.controlSize = .small
        loginApprovalRow.orientation = .horizontal
        loginApprovalRow.alignment = .centerY
        loginApprovalRow.addArrangedSubview(approvalLabel)
        loginApprovalRow.addArrangedSubview(openLoginBtn)
        settingsStack.addArrangedSubview(loginApprovalRow)
        loginApprovalRow.widthAnchor.constraint(equalTo: settingsStack.widthAnchor).isActive = true

        loginErrorLabel.font = .systemFont(ofSize: 11)
        loginErrorLabel.textColor = .systemRed
        settingsStack.addArrangedSubview(loginErrorLabel)

        let innerDivider = NSBox()
        innerDivider.boxType = .separator
        settingsStack.addArrangedSubview(innerDivider)
        innerDivider.widthAnchor.constraint(equalTo: settingsStack.widthAnchor).isActive = true

        // Updates
        autoCheckToggle.target = self
        autoCheckToggle.action = #selector(autoCheckToggled)
        settingsStack.addArrangedSubview(autoCheckToggle)

        autoDownloadToggle.target = self
        autoDownloadToggle.action = #selector(autoDownloadToggled)
        settingsStack.addArrangedSubview(autoDownloadToggle)

        checkUpdatesButton.target = self
        checkUpdatesButton.action = #selector(checkUpdatesTapped)
        settingsStack.addArrangedSubview(checkUpdatesButton)

        // Advanced disclosure
        advancedToggle.setButtonType(.pushOnPushOff)
        advancedToggle.isBordered = false
        advancedToggle.font = .systemFont(ofSize: 11)
        advancedToggle.title = "▸ Advanced"
        advancedToggle.target = self
        advancedToggle.action = #selector(toggleAdvanced)
        settingsStack.addArrangedSubview(advancedToggle)

        let faviconInfo = NSTextField(wrappingLabelWithString: "Heliarc keeps up to 512 favicons locally. Resetting does not change Helium's browser data.")
        faviconInfo.font = .systemFont(ofSize: 11)
        faviconInfo.textColor = .secondaryLabelColor
        let resetFaviconsButton = makeLinkButton(title: "Reset favicon cache", action: #selector(resetFaviconCacheTapped))
        advancedContainer.orientation = .vertical
        advancedContainer.alignment = .leading
        advancedContainer.spacing = 6
        advancedContainer.addArrangedSubview(faviconInfo)
        advancedContainer.addArrangedSubview(resetFaviconsButton)
        advancedContainer.isHidden = true
        settingsStack.addArrangedSubview(advancedContainer)
        advancedContainer.widthAnchor.constraint(equalTo: settingsStack.widthAnchor).isActive = true

        let resetDefaultsButton = makeLinkButton(title: "Reset to defaults", action: #selector(resetDefaultsTapped))
        settingsStack.addArrangedSubview(resetDefaultsButton)

        stack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Footer
        let outerDivider = NSBox()
        outerDivider.boxType = .separator
        stack.addArrangedSubview(outerDivider)
        outerDivider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        footerHint.font = .systemFont(ofSize: 12)
        footerHint.textColor = .secondaryLabelColor
        footerHint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let feedbackButton = NSButton(title: "Send feedback…", target: self, action: #selector(sendFeedbackTapped))
        let doneButton = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        doneButton.keyEquivalent = "\r"

        let footer = NSStackView(views: [footerHint, feedbackButton, doneButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        window?.contentView = root
    }

    private func refresh() {
        accessibilityRow.update(
            detail: permissions.accessibility ? "Ready" : "Required for the global Ctrl-Tab shortcut",
            ready: permissions.accessibility,
            buttonTitle: "Allow"
        )
        screenRecordingRow.update(
            detail: permissions.screenRecording ? "Ready — low-resolution thumbnail snapshots enabled" : "Optional — enables cached tab thumbnails",
            ready: permissions.screenRecording,
            buttonTitle: permissions.screenRecordingPreviouslyRequested ? "Open Settings" : "Allow"
        )
        let automationButtonTitle: String
        let waitingForAccessibility = permissions.automationWaitingForAccessibility && !permissions.accessibility
        if permissions.automationDenied {
            automationButtonTitle = "Open Settings"
        } else if waitingForAccessibility {
            automationButtonTitle = "Check"
        } else {
            automationButtonTitle = "Retry"
        }
        automationRow.update(
            detail: permissions.automationMessage,
            ready: permissions.automationReady,
            buttonTitle: automationButtonTitle,
            buttonEnabled: !waitingForAccessibility
        )

        shortcutRecorder.shortcut = settings.tabSwitch
        maxTabsPopup.selectItem(withTag: settings.maxRecentTabs)
        animateToggle.state = settings.animateSelection ? .on : .off
        menuBarToggle.state = settings.showMenuBarIcon ? .on : .off
        menuBarHiddenHint.isHidden = settings.showMenuBarIcon
        loginToggle.state = settings.launchAtLogin ? .on : .off
        loginApprovalRow.isHidden = !settings.launchAtLoginNeedsApproval
        if !settings.launchAtLoginNeedsApproval, let error = settings.launchAtLoginError {
            loginErrorLabel.stringValue = error
            loginErrorLabel.isHidden = false
        } else {
            loginErrorLabel.isHidden = true
        }

        autoCheckToggle.state = updateService.automaticallyChecksForUpdates ? .on : .off
        autoDownloadToggle.state = updateService.automaticallyDownloadsUpdates ? .on : .off
        autoDownloadToggle.isEnabled = updateService.automaticallyChecksForUpdates
        checkUpdatesButton.isEnabled = updateService.canCheckForUpdates

        footerHint.stringValue = settings.tabSwitch.map {
            "Use \($0.displayString) and add Shift to reverse while Helium is frontmost."
        } ?? "The global tab-switch shortcut is disabled."

        fitWindowHeight()
    }

    private func fitWindowHeight() {
        guard let window, let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fitting = contentView.fittingSize
        let currentFrame = window.frame
        let contentHeight = fitting.height
        let frameSize = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 500, height: contentHeight)).size
        if abs(currentFrame.height - frameSize.height) > 1 {
            let newOriginY = currentFrame.maxY - frameSize.height
            window.setFrame(NSRect(x: currentFrame.origin.x, y: newOriginY, width: frameSize.width, height: frameSize.height), display: true)
        }
    }

    private func makeKeyValueRow(label: String, trailing: [NSView]) -> NSStackView {
        let title = NSTextField(labelWithString: label)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [title, spacer] + trailing)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func makeLinkButton(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 11)
        button.contentTintColor = .linkColor
        return button
    }

    @objc private func clearShortcutTapped() { settings.tabSwitch = nil }
    @objc private func maxTabsChanged() { settings.maxRecentTabs = maxTabsPopup.selectedTag() }
    @objc private func animateToggled() { settings.animateSelection = animateToggle.state == .on }
    @objc private func menuBarToggled() { settings.showMenuBarIcon = menuBarToggle.state == .on }
    @objc private func loginToggled() { settings.setLaunchAtLogin(loginToggle.state == .on) }
    @objc private func openLoginItemsTapped() { settings.openLoginItemsSettings() }
    @objc private func autoCheckToggled() { updateService.setAutomaticallyChecksForUpdates(autoCheckToggle.state == .on) }
    @objc private func autoDownloadToggled() { updateService.setAutomaticallyDownloadsUpdates(autoDownloadToggle.state == .on) }
    @objc private func checkUpdatesTapped() { updateService.checkForUpdates() }
    @objc private func resetFaviconCacheTapped() { onResetFaviconCache() }
    @objc private func resetDefaultsTapped() { settings.reset() }
    @objc private func sendFeedbackTapped() { onSendFeedback() }
    @objc private func doneTapped() { window?.close() }

    @objc private func toggleAdvanced() {
        let expanded = advancedContainer.isHidden
        advancedContainer.isHidden = !expanded
        advancedToggle.title = expanded ? "▾ Advanced" : "▸ Advanced"
        fitWindowHeight()
    }
}

private final class RoundedBoxView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.secondaryLabelColor.withAlphaComponent(0.06).cgColor
    }
}

private final class PermissionRowView: NSView {
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButton: NSButton
    var onAction: (() -> Void)?

    init(title: String, buttonTitle: String) {
        titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 2
        actionButton = NSButton(title: buttonTitle, target: nil, action: nil)
        super.init(frame: .zero)

        actionButton.target = self
        actionButton.action = #selector(tapped)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),
        ])

        let textStack = NSStackView(views: [titleLabel, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [iconView, textStack, spacer, actionButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(detail: String, ready: Bool, buttonTitle: String? = nil, buttonEnabled: Bool = true) {
        detailLabel.stringValue = detail
        if let buttonTitle {
            actionButton.title = buttonTitle
        }
        actionButton.isEnabled = buttonEnabled
        let symbol = ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        iconView.contentTintColor = ready ? .systemGreen : .systemOrange
        actionButton.isHidden = ready
    }

    @objc private func tapped() {
        onAction?()
    }
}
