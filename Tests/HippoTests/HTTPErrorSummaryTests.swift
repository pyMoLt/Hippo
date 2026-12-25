import XCTest
@testable import HippoCore

final class HTTPErrorSummaryTests: XCTestCase {
    func testHTMLPageShowsOnlyItsTitle() {
        let cloudflare = """
        <!doctype html>
        <!--[if lt IE 7]> <html class="no-js ie6 oldie" lang="en-US"> <![endif]-->
        <head><title>ai.example.org | 530: The origin has been unregistered from Argo Tunnel</title></head><body>…</body>
        """
        XCTAssertEqual(HTTPErrorSummary.message(status: 530, body: cloudflare),
                       "HTTP 530 · ai.example.org | 530: The origin has been unregistered from Argo Tunnel")
        XCTAssertEqual(HTTPErrorSummary.message(status: 502, body: "<html><body>bad</body></html>"),
                       "HTTP 502 · " + HTTPURLResponse.localizedString(forStatusCode: 502))
    }

    func testJSONAndPlainErrors() {
        XCTAssertEqual(HTTPErrorSummary.text(#"{"error":{"message":"model not found"}}"#), "model not found")
        XCTAssertEqual(HTTPErrorSummary.text(#"{"detail":"Not Found"}"#), "Not Found")
        XCTAssertEqual(HTTPErrorSummary.text("  plain\n text  "), "plain text")
    }
}
