import Foundation
import SlackRemoteCore
@testable import SlackRemoteWeb
import Testing

struct FileDownloaderTests {
    @Test(arguments: [
        "https://files.slack.com/files-pri/T0123-F0123/download/report.pdf",
        "https://slack.com/files/report.pdf",
        "https://files-origin.slack.com/files-pri/T0123-F0123/report.pdf",
    ])
    func acceptsSlackHTTPSURLs(_ raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(try FileDownloader.validateURL(url) == url)
    }

    @Test(arguments: [
        "http://files.slack.com/files-pri/T0123-F0123/report.pdf",
        "https://example.com/report.pdf",
        "https://files.slack.com.evil.example/report.pdf",
        "https://user@files.slack.com/files-pri/T0123-F0123/report.pdf",
        "https://user:pass@files.slack.com/files-pri/T0123-F0123/report.pdf",
    ])
    func rejectsNonSlackOrUnsafeURLs(_ raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(throws: RemoteError.slackAPI(method: "files.info", error: "invalid_download_url")) {
            _ = try FileDownloader.validateURL(url)
        }
    }

    @Test func redirectKeepsCookiesOnSameSlackHostAndStripsOnHostChange() throws {
        let origin = try #require(URL(string: "https://files.slack.com/files-pri/a/report.pdf"))

        var sameHostRequest = URLRequest(url: try #require(URL(string: "https://files.slack.com/files-pri/b/report.pdf")))
        sameHostRequest.setValue("d=secret-cookie", forHTTPHeaderField: "Cookie")
        sameHostRequest.setValue("TestAgent", forHTTPHeaderField: "User-Agent")
        let kept = try #require(FileDownloader.redirectRequest(from: origin, to: sameHostRequest))
        #expect(kept.value(forHTTPHeaderField: "Cookie") == "d=secret-cookie")
        #expect(kept.value(forHTTPHeaderField: "User-Agent") == "TestAgent")

        var otherHostRequest = URLRequest(url: try #require(URL(string: "https://files-origin.slack.com/files-pri/b/report.pdf")))
        otherHostRequest.setValue("d=secret-cookie", forHTTPHeaderField: "Cookie")
        otherHostRequest.setValue("TestAgent", forHTTPHeaderField: "User-Agent")
        let stripped = try #require(FileDownloader.redirectRequest(from: origin, to: otherHostRequest))
        #expect(stripped.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(stripped.value(forHTTPHeaderField: "User-Agent") == "TestAgent")
    }

    @Test(arguments: [
        "https://cdn.example.com/report.pdf",
        "http://files.slack.com/files-pri/b/report.pdf",
        "https://user@files.slack.com/files-pri/b/report.pdf",
        "https://slack.com.attacker.example/report.pdf",
    ])
    func rejectsRedirectsOutsideSlackHTTPS(_ raw: String) throws {
        let origin = try #require(URL(string: "https://files.slack.com/files-pri/a/report.pdf"))
        let proposed = URLRequest(url: try #require(URL(string: raw)))
        #expect(FileDownloader.redirectRequest(from: origin, to: proposed) == nil)
    }

    @Test(arguments: [
        ("text/html; charset=utf-8", "application/pdf", true),
        ("text/html", nil, true),
        ("TEXT/HTML; charset=UTF-8", "image/png", true),
        ("text/html; charset=utf-8", "text/html", false),
        ("application/pdf", "application/pdf", false),
        ("application/octet-stream", nil, false),
    ])
    func detectsSignInHTMLFallback(_ contentType: String?, _ expected: String?, _ unexpected: Bool) {
        #expect(FileDownloader.isUnexpectedHTMLResponse(contentType: contentType, expectedMimetype: expected) == unexpected)
    }
}
