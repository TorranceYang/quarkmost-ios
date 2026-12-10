import UIKit
import SafariServices

/// One place every screen uses to navigate: open a channel, a thread, a permalink, a profile.
@MainActor
final class Router {
    static let shared = Router()
    weak var root: RootSplitViewController?

    func openChannel(_ channelId: String, focusComposer: Bool = false) {
        dismissModals { self.root?.openConversation(channelId: channelId, rootId: nil, focusComposer: focusComposer) }
    }

    func openThread(channelId: String, rootId: String) {
        dismissModals { self.root?.openConversation(channelId: channelId, rootId: rootId, focusComposer: false) }
    }

    /// A post from search, mentions, saved or a permalink: replies open their thread; channel posts
    /// open the permalink view with "Jump to recent messages", like the official app.
    func openPost(_ post: Post) {
        if post.isReply { openThread(channelId: post.channelId, rootId: post.rootId); return }
        openPermalink(postId: post.id)
    }

    func openPermalink(postId: String) {
        let vc = PermalinkViewController(postId: postId)
        top?.present(vc.wrappedForModal(), animated: true)
    }

    func showDetail(_ vc: UIViewController) {
        dismissModals { self.root?.showDetail(vc) }
    }

    func showProfile(userId: String, channelId: String? = nil) {
        let vc = UserProfileViewController(userId: userId, channelId: channelId)
        top?.present(vc, animated: true)
    }

    func showProfile(username: String, channelId: String? = nil) {
        if let user = AppSession.shared.user(username: username) { showProfile(userId: user.id, channelId: channelId); return }
        Task {
            guard let user = try? await AppSession.shared.client.user(username: username) else { return }
            AppSession.shared.cache([user])
            showProfile(userId: user.id, channelId: channelId)
        }
    }

    /// Opens a DM with someone, creating it if needed.
    func openDirect(userId: String) {
        Task {
            do { openChannel(try await AppSession.shared.openDirect(with: [userId]).id) }
            catch { top?.showError(error) }
        }
    }

    func openChannel(named name: String) {
        if let channel = AppSession.shared.channel(named: name) { openChannel(channel.id); return }
        top?.showToast("You're not a member of ~\(name)")
    }

    /// Links: permalinks and channel links on our own server stay in the app. Everything else goes to
    /// the app that owns it when one is installed (Google Maps, TestFlight, App Store, YouTube, Phone,
    /// Mail…), and only falls back to the in-app browser when no app wants it.
    func open(url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        let isWeb = scheme == "http" || scheme == "https"
        if isWeb, url.host?.lowercased() == ServerConfig.baseURL.host?.lowercased() {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 3, parts[1] == "pl" { openPermalink(postId: parts[2]); return }
            if parts.count >= 3, parts[1] == "channels" { openChannel(named: parts[2]); return }
            if parts.count >= 3, parts[1] == "messages", parts[2].hasPrefix("@") {
                showProfile(username: String(parts[2].dropFirst())); return
            }
            showInAppBrowser(url)
            return
        }
        Task { await openExternally(url, isWeb: isWeb) }
    }

    private func openExternally(_ url: URL, isWeb: Bool) async {
        let app = UIApplication.shared
        // tel:, mailto:, sms:, maps:, itms-beta:, comgooglemaps:, and any other app's own scheme.
        guard isWeb else {
            if !(await app.open(url)) { top?.showToast("No installed app can open this link") }
            return
        }
        // Apple's own web links (App Store, Apple Maps, Music…) are routed by iOS to its apps.
        if ExternalLinks.isSystemAppLink(url) { _ = await app.open(url); return }
        // A universal link claimed by an installed app opens that app directly.
        if await app.open(url, options: [.universalLinksOnly: true]) { return }
        // Apps that don't claim their web links, but do have a URL scheme.
        for candidate in ExternalLinks.appSchemeURLs(for: url) {
            if await app.open(candidate) { return }
        }
        showInAppBrowser(url)
    }

    private func showInAppBrowser(_ url: URL) {
        let safari = SFSafariViewController(url: url)
        safari.preferredControlTintColor = Theme.current.linkColor
        top?.present(safari, animated: true)
    }

    func search(_ terms: String) {
        dismissModals { self.root?.homeTabs.showSearch(terms: terms) }
    }

    var top: UIViewController? {
        var vc: UIViewController? = root
        while let presented = vc?.presentedViewController, !presented.isBeingDismissed { vc = presented }
        return vc
    }

    private func dismissModals(then run: @escaping () -> Void) {
        if let root, root.presentedViewController != nil { root.dismiss(animated: true, completion: run) } else { run() }
    }
}

/// Maps web links to the native apps that handle them.
enum ExternalLinks {
    /// Hosts iOS itself hands to a built-in app when opened with `UIApplication.open`.
    private static let systemHosts: Set<String> = [
        "apps.apple.com", "itunes.apple.com", "maps.apple.com", "music.apple.com",
        "podcasts.apple.com", "books.apple.com", "tv.apple.com",
    ]

    static func isSystemAppLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return systemHosts.contains(host)
    }

    /// App-scheme versions of a web link, tried in order; each one opens only if its app is installed.
    static func appSchemeURLs(for url: URL) -> [URL] {
        guard let host = url.host?.lowercased() else { return [] }
        let path = url.path.lowercased()
        var out: [URL] = []
        // TestFlight: https://testflight.apple.com/join/CODE -> itms-beta://testflight.apple.com/join/CODE
        if host == "testflight.apple.com", let u = replacingScheme(of: url, with: "itms-beta") { out.append(u) }
        // Google Maps: comgooglemapsurl:// takes a maps web URL with its scheme swapped
        // (developers.google.com/maps/documentation/urls/ios-urlscheme).
        if isGoogleMaps(host: host, path: path), let u = replacingScheme(of: url, with: "comgooglemapsurl") {
            out.append(u)
        }
        return out
    }

    private static func isGoogleMaps(host: String, path: String) -> Bool {
        if host == "maps.google.com" || host == "maps.app.goo.gl" { return true }
        if host == "goo.gl", path.hasPrefix("/maps") { return true }
        let googleDomain = host == "google.com" || host.hasPrefix("www.google.") || host.hasPrefix("google.")
        return googleDomain && path.hasPrefix("/maps")
    }

    private static func replacingScheme(of url: URL, with scheme: String) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = scheme
        return parts.url
    }
}
