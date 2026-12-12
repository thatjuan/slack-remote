import Foundation
@testable import SlackRemoteWeb
import Testing
import WebKit

@MainActor
@Suite(.serialized)
struct BrowserContinuationTests {
    private static let destination = URL(string: "https://app.slack.com/client/TEXAMPLE")!

    @Test func followsVisibleBrowserLinkBesideDesktopLink() async throws {
        let fixture = try await Fixture.load("""
            <a href="slack://open">Open Slack</a>
            <p>Not working? You can also use <a href="\(Self.destination)" target="_blank">Slack in your browser</a>.</p>
            <a href="https://app.slack.com/client/TOTHER" hidden>Use Slack in your browser</a>
            """)

        let continuation = await SignInWindowController.browserContinuation(
            in: fixture.webView, from: fixture.url, timeout: .zero
        )
        #expect(continuation == Self.destination)
    }

    @Test func limitsMatchingToMarkedInterstitial() async throws {
        let fixture = try await Fixture.load("""
            <a href="https://app.slack.com/client/TOTHER">Use Slack in the browser</a>
            <main data-qa="ssb_redirect_loading_page">
                <a href="/client/TEXAMPLE">Use <strong>Slack</strong> in your browser</a>
            </main>
            """, at: URL(string: "https://app.slack.com/launch")!)

        let continuation = await SignInWindowController.browserContinuation(
            in: fixture.webView, from: fixture.url, timeout: .zero
        )
        #expect(continuation == Self.destination)
    }

    @Test func waitsForBrowserLinkInsertedAfterLoad() async throws {
        let fixture = try await Fixture.load("<p>Launching Slack</p>")
        let poll = Task {
            await SignInWindowController.browserContinuation(in: fixture.webView, from: fixture.url)
        }
        defer { poll.cancel() }
        try await Task.sleep(for: .milliseconds(400))
        try await fixture.insertBrowserLink(to: Self.destination)

        #expect(await poll.value == Self.destination)
    }

    @Test func cancellationBeforeTheLinkAppearsStopsThePoll() async throws {
        let fixture = try await Fixture.load("<p>Launching Slack</p>")
        let poll = Task {
            await SignInWindowController.browserContinuation(in: fixture.webView, from: fixture.url)
        }
        defer { poll.cancel() }
        try await Task.sleep(for: .milliseconds(400))
        poll.cancel()
        try await fixture.insertBrowserLink(to: Self.destination)

        #expect(await poll.value == nil)
    }

    @Test(arguments: [
        #"<a href="https://slack.com.example.org/client/TEXAMPLE">Use Slack in the browser</a>"#,
        #"<a href="slack://open">Use Slack in the browser</a>"#,
        #"<a href="/ssb/redirect?entry_point=get_started#continue">Use Slack in the browser</a>"#,
        #"<a href="https://app.slack.com/client/TEXAMPLE" style="visibility: hidden">Use Slack in the browser</a>"#,
        #"<a href="https://app.slack.com/client/TEXAMPLE">Open workspace</a>"#,
        """
        <a href="https://app.slack.com/client/TEXAMPLE">Use Slack in the browser</a>
        <a href="https://app.slack.com/client/TOTHER">Use Slack in your browser</a>
        """,
    ])
    func skipsUnusableOrAmbiguousLinks(html: String) async throws {
        let fixture = try await Fixture.load(html)
        let continuation = await SignInWindowController.browserContinuation(
            in: fixture.webView, from: fixture.url, timeout: .zero
        )
        #expect(continuation == nil)
    }

    @Test(arguments: ["https://slack.com/signin", "https://example.org/ssb/redirect"])
    func leavesSignInPagesAvailable(source: String) async throws {
        let fixture = try await Fixture.load(
            #"<a href="https://app.slack.com/client/TEXAMPLE">Use Slack in the browser</a>"#,
            at: try #require(URL(string: source))
        )
        let continuation = await SignInWindowController.browserContinuation(
            in: fixture.webView, from: fixture.url, timeout: .zero
        )
        #expect(continuation == nil)
    }

    @MainActor
    private final class Fixture: NSObject, WKNavigationDelegate {
        let url: URL
        let webView: WKWebView
        private var loaded: CheckedContinuation<Void, Error>?

        private init(url: URL) {
            self.url = url
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 460, height: 700), configuration: configuration)
            super.init()
            webView.navigationDelegate = self
        }

        // A local reconstruction of the launch interstitial using a fictional Slack workspace.
        static func load(_ html: String,
                         at url: URL = URL(string: "https://example.slack.com/ssb/redirect?entry_point=get_started")!) async throws -> Fixture {
            let fixture = Fixture(url: url)
            try await withCheckedThrowingContinuation { continuation in
                fixture.loaded = continuation
                fixture.webView.loadHTMLString("<!doctype html><body>\(html)</body>", baseURL: url)
            }
            #expect(fixture.webView.url == url)
            return fixture
        }

        func insertBrowserLink(to url: URL) async throws {
            _ = try await webView.callAsyncJavaScript("""
                const link = document.createElement('a');
                link.href = destination;
                link.textContent = 'Use Slack in the browser';
                document.body.append(link);
                """, arguments: ["destination": url.absoluteString], in: nil, contentWorld: .defaultClient)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded?.resume()
            loaded = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            loaded?.resume(throwing: error)
            loaded = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            loaded?.resume(throwing: error)
            loaded = nil
        }
    }
}
