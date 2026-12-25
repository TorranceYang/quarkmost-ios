import UIKit

/// Search tab (`screens/home/search`): a field on the sidebar color, search options and recent
/// searches before you search, then Messages / Files results.
final class SearchViewController: UIViewController, UITextFieldDelegate {
    private let header = TabHeaderView(title: "Search")
    private let field = FlatSearchField(placeholder: "Search messages & files", onSidebar: true)
    private let initial = StackScreenViewController()
    private let segment = FlatTabs(["Messages", "Files"])
    private let container = UIView()
    private var results: PostResultsViewController?
    private var files: FileListViewController?
    private var pendingTerms: String?

    private static let recentKey = "recentSearches"
    private var recent: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(15)), forKey: Self.recentKey) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let theme = Theme.current
        view.backgroundColor = theme.centerChannelBg
        let fieldWrap = UIView()
        fieldWrap.backgroundColor = theme.sidebarBg
        field.returnKeyType = .search
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in
            if self?.field.text?.isEmpty ?? true { self?.showInitial() }
        }, for: .editingChanged)
        segment.onChange = { [weak self] _ in self?.showResultsTab() }
        segment.isHidden = true

        [header, fieldWrap, segment, container].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        field.translatesAutoresizingMaskIntoConstraints = false
        fieldWrap.addSubview(field)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor), header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fieldWrap.topAnchor.constraint(equalTo: header.bottomAnchor),
            fieldWrap.leadingAnchor.constraint(equalTo: view.leadingAnchor), fieldWrap.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            field.topAnchor.constraint(equalTo: fieldWrap.topAnchor),
            field.bottomAnchor.constraint(equalTo: fieldWrap.bottomAnchor, constant: -16),
            field.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            field.heightAnchor.constraint(equalToConstant: 40),
            segment.topAnchor.constraint(equalTo: fieldWrap.bottomAnchor, constant: 12),
            segment.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            segment.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            container.topAnchor.constraint(equalTo: fieldWrap.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor), container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // The switch sits above the results area, which would otherwise swallow its taps.
        view.bringSubviewToFront(segment)
        addChild(initial)
        embed(initial.view)
        initial.didMove(toParent: self)
        showInitial()
        if let pendingTerms { run(pendingTerms) }
    }

    func focus() { field.becomeFirstResponder() }

    private func embed(_ v: UIView, top: CGFloat = 0) {
        container.subviews.forEach { $0.removeFromSuperview() }
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: container.topAnchor, constant: top), v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor), v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    private func showInitial() {
        segment.isHidden = true
        embed(initial.view)
        initial.clear()
        initial.addSectionTitle("Search options")
        let modifiers = [("From:", "a specific user"), ("In:", "a specific channel"), ("On:", "a specific date"),
                         ("Before:", "before a date"), ("After:", "after a date"),
                         ("-", "exclude search terms"), ("\"\"", "messages with phrases")]
        for (term, description) in modifiers {
            initial.stack.addArrangedSubview(MenuRow(icon: "plus-box-outline".ifKnown("plus"), title: term, subtitle: description) { [weak self] in
                self?.insert(term)
            })
        }
        let recent = self.recent
        if !recent.isEmpty {
            initial.addDivider()
            initial.addSectionTitle("Recent searches in \(AppSession.shared.team?.displayName ?? "this team")")
            for term in recent {
                initial.stack.addArrangedSubview(MenuRow(icon: "clock-outline", title: term) { [weak self] in self?.run(term) })
            }
            initial.stack.addArrangedSubview(MenuRow(icon: "close", title: "Clear recent searches") { [weak self] in
                self?.recent = []
                self?.showInitial()
            })
        }
    }

    private func insert(_ term: String) {
        var text = field.text ?? ""
        if !text.isEmpty && !text.hasSuffix(" ") { text += " " }
        if term == "\"\"" {
            field.text = text + "\"\""
            field.becomeFirstResponder()
            if let end = field.position(from: field.endOfDocument, offset: -1) {
                field.selectedTextRange = field.textRange(from: end, to: end)
            }
            return
        }
        field.text = text + term.lowercased()
        field.becomeFirstResponder()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let terms = (textField.text ?? "").trimmingCharacters(in: .whitespaces)
        if !terms.isEmpty { run(terms) }
        textField.resignFirstResponder()
        return true
    }

    func run(_ terms: String) {
        guard isViewLoaded else { pendingTerms = terms; return }
        pendingTerms = nil
        field.text = terms
        field.resignFirstResponder()
        recent = [terms] + recent.filter { $0 != terms }

        results.map { $0.willMove(toParent: nil); $0.removeFromParent() }
        files.map { $0.willMove(toParent: nil); $0.removeFromParent() }
        let r = PostResultsViewController(
            title: nil, emptyState: .init(icon: "magnify", title: "No matches found for “\(terms)”",
                                          text: "Check the spelling or try another search.")) {
            guard let team = AppSession.shared.team else { return [] }
            return try await AppSession.shared.client.searchPosts(teamId: team.id, terms: terms).orderedPosts
        }
        let f = FileListViewController(emptyText: "No files matching “\(terms)”") {
            guard let team = AppSession.shared.team else { return [] }
            return try await AppSession.shared.client.searchFiles(teamId: team.id, terms: terms).ordered
        }
        addChild(r); addChild(f)
        r.didMove(toParent: self); f.didMove(toParent: self)
        results = r
        files = f
        segment.isHidden = false
        segment.select(0)
        showResultsTab()
    }

    private func showResultsTab() {
        guard let results, let files else { return }
        embed(segment.selectedIndex == 0 ? results.view : files.view, top: 56)
        view.bringSubviewToFront(segment)
    }
}
