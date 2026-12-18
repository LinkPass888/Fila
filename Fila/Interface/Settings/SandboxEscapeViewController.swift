import AlertController
import FilaBackendUI
import FilaClient
import SnapKit
import Then
import UIKit

final class SandboxEscapeViewController: UITableViewController, UITextFieldDelegate {
    private enum Section: Hashable { case backend, token, tokenPaths }
    private enum Row: Hashable {
        case backend, supportedSystems
        case tokenField, importTokens, pasteFromClipboard, clearTokens
        case tokenPath(String)
    }

    private static let tokenCellIdentifier = "SandboxEscapeTokenCell"

    private let version = SandboxEscapeSupport.currentVersion
    private var tokenInput = ""
    private var tokenPaths: [String] = SandboxTokenStore.activeTokenPaths

    private var systemSupported: Bool { SandboxEscapeSupport.isSystemSupported(version) }
    private var availableBackends: [ExploitBackend] { ExploitBackend.supported(on: version) }

    private var sections: [Section] {
        tokenPaths.isEmpty ? [.backend, .token] : [.backend, .token, .tokenPaths]
    }

    private func rows(in section: Section) -> [Row] {
        switch section {
        case .backend:
            [.backend, .supportedSystems]
        case .token:
            [.tokenField, .importTokens, .pasteFromClipboard] + (tokenPaths.isEmpty ? [] : [.clearTokens])
        case .tokenPaths:
            tokenPaths.map { .tokenPath($0) }
        }
    }

    init() { super.init(style: .insetGrouped) }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tokenPaths = SandboxTokenStore.activeTokenPaths
        tableView.reloadData()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Sandbox Escape")
        navigationItem.backButtonDisplayMode = .minimal
        tableView.do {
            $0.register(TokenInputCell.self, forCellReuseIdentifier: Self.tokenCellIdentifier)
            $0.rowHeight = UITableView.automaticDimension
            $0.estimatedRowHeight = FilaUI.minimumTapTarget
            $0.contentInset.bottom = FilaUI.Spacing.settingsTail
            $0.keyboardDismissMode = .onDrag
        }
    }

    // MARK: - Table data

    override func numberOfSections(in _: UITableView) -> Int {
        sections.count
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows(in: sections[section]).count
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .backend: String(localized: "Sandbox Escape")
        case .token: String(localized: "hotd0g Token")
        case .tokenPaths: String(localized: "Active Token Paths")
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .backend:
            systemSupported
                ? String(localized: "hotd0g works without an App Group; worse_query requires a provisioning profile that includes one.")
                : String(localized: "Sandbox escape is not supported on this version of iOS. Fila stays limited to its own Documents folder.")
        case .token:
            String(localized: "Tokens issued by the blobswap helper app let Fila open the covered paths without the hotd0g XPC chain.")
        case .tokenPaths:
            nil
        }
    }

    override func tableView(_: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        let row = rows(in: sections[indexPath.section])[indexPath.row]
        switch row {
        case .backend where systemSupported && availableBackends.count > 1:
            return indexPath
        case .importTokens, .pasteFromClipboard, .clearTokens:
            return indexPath
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows(in: sections[indexPath.section])[indexPath.row] {
        case .backend:
            chooseBackend()
        case .importTokens:
            importTokens(tokenInput)
        case .pasteFromClipboard:
            pasteFromClipboard()
        case .clearTokens:
            clearTokens()
        default:
            break
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows(in: sections[indexPath.section])[indexPath.row]
        switch row {
        case .backend:
            return backendCell(in: tableView, indexPath: indexPath)
        case .supportedSystems:
            return factCell(in: tableView, indexPath: indexPath, title: String(localized: "Supported Systems"), value: requirement)
        case .tokenField:
            return tokenFieldCell(in: tableView, indexPath: indexPath)
        case .importTokens:
            return actionCell(in: tableView, indexPath: indexPath, title: String(localized: "Import Tokens"))
        case .pasteFromClipboard:
            return actionCell(in: tableView, indexPath: indexPath, title: String(localized: "Paste from Clipboard"))
        case .clearTokens:
            return actionCell(in: tableView, indexPath: indexPath, title: String(localized: "Clear Tokens"), destructive: true)
        case let .tokenPath(path):
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = UIListContentConfiguration.cell()
            content.text = path
            content.textProperties.font = FilaUI.Font.monospacedFootnote
            content.textProperties.numberOfLines = 0
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            return cell
        }
    }

    // MARK: - Cells

    private func backendCell(in tableView: UITableView, indexPath: IndexPath) -> UITableViewCell {
        let title = String(localized: "Exploit")
        if !systemSupported || availableBackends.isEmpty {
            return factCell(in: tableView, indexPath: indexPath, title: title, value: String(localized: "Unsupported System"))
        }
        if availableBackends.count == 1, let only = availableBackends.first {
            return factCell(in: tableView, indexPath: indexPath, title: title, value: only.title)
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        content.text = title
        content.textProperties.numberOfLines = 0
        content.secondaryText = SandboxAccess.backend.title
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.selectionStyle = .default
        return cell
    }

    private func chooseBackend() {
        guard presentedViewController == nil else { return }
        let backends = availableBackends
        let alert = AlertViewController(
            title: String.LocalizationValue("Exploit"),
            message: String.LocalizationValue("hotd0g works without an App Group; worse_query requires a provisioning profile that includes one."),
        ) { [weak self] context in
            let current = SandboxAccess.backend
            for option in backends {
                context.addAction(
                    title: String.LocalizationValue(option.title),
                    attribute: option == current ? .accent : .normal,
                ) {
                    context.dispose {
                        guard option != SandboxAccess.backend else { return }
                        SandboxAccess.backend = option
                        DispatchQueue.main.async { self?.tableView.reloadData() }
                    }
                }
            }
            context.addAction(title: String.LocalizationValue("Cancel")) { context.dispose() }
        }
        present(alert, animated: true)
    }

    private func factCell(in tableView: UITableView, indexPath: IndexPath, title: String, value: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        content.text = title
        content.textProperties.numberOfLines = 0
        content.secondaryText = value
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        return cell
    }

    private func actionCell(in tableView: UITableView, indexPath: IndexPath, title: String, destructive: Bool = false) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.cell()
        content.text = title
        content.textProperties.numberOfLines = 0
        if destructive { content.textProperties.color = .systemRed }
        cell.contentConfiguration = content
        return cell
    }

    private func tokenFieldCell(in tableView: UITableView, indexPath: IndexPath) -> UITableViewCell {
        let cell = (tableView.dequeueReusableCell(withIdentifier: Self.tokenCellIdentifier, for: indexPath) as? TokenInputCell)
            ?? TokenInputCell(style: .default, reuseIdentifier: Self.tokenCellIdentifier)
        let placeholder = String(localized: "Paste hotd0g token")
        cell.textField.do {
            $0.placeholder = placeholder
            $0.accessibilityLabel = placeholder
            if $0.text != tokenInput { $0.text = tokenInput }
            $0.removeTarget(nil, action: nil, for: .editingChanged)
            $0.addTarget(self, action: #selector(tokenFieldChanged(_:)), for: .editingChanged)
            $0.delegate = self
        }
        return cell
    }

    private var requirement: String {
        switch SandboxAccess.backend {
        case .hotd0g: String(localized: "iOS/iPadOS 18.0 – 27.4 Beta 1")
        case .worseQuery: String(localized: "iOS/iPadOS 26.0 – 27.3 Beta 1")
        }
    }

    // MARK: - Actions

    @objc private func tokenFieldChanged(_ field: UITextField) {
        tokenInput = field.text ?? ""
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func importTokens(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            Toast.show(String(localized: "Paste a hotd0g token first."))
            return
        }
        let result = SandboxTokenStore.importTokens(trimmed)
        tokenPaths = SandboxTokenStore.activeTokenPaths
        if result.consumed > 0 {
            tokenInput = ""
            view.endEditing(true)
            Toast.show(String(localized: "Tokens imported."))
        } else {
            Toast.show(String(localized: "No valid tokens were found."))
        }
        tableView.reloadWithAnimation()
    }

    private func pasteFromClipboard() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else {
            Toast.show(String(localized: "Clipboard is empty."))
            return
        }
        tokenInput = raw
        importTokens(raw)
    }

    private func clearTokens() {
        SandboxTokenStore.clearImportedTokens()
        tokenPaths = []
        Toast.show(String(localized: "Tokens cleared."))
        tableView.reloadWithAnimation()
    }
}

private final class TokenInputCell: UITableViewCell {
    let textField = UITextField()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        textField.do {
            $0.font = FilaUI.Font.monospacedFootnote
            $0.adjustsFontForContentSizeCategory = true
            $0.textAlignment = .left
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.spellCheckingType = .no
            $0.smartQuotesType = .no
            $0.smartDashesType = .no
            $0.smartInsertDeleteType = .no
            $0.keyboardType = .asciiCapable
            $0.returnKeyType = .done
            $0.clearButtonMode = .whileEditing
        }
        contentView.addSubview(textField)
        textField.snp.makeConstraints { make in
            make.edges.equalTo(contentView.layoutMarginsGuide)
            make.height.greaterThanOrEqualTo(FilaUI.minimumTapTarget - 2 * FilaUI.Spacing.small)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }
}
