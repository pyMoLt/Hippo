import XCTest
@testable import HippoIPC

final class RephraseTests: XCTestCase {
    func testVariantsAreCleanedAndDeduplicated() {
        let text = """
        1. Symptome der Lithiumintoxikation
        - „Anzeichen einer Lithiumvergiftung“
        Welche Symptome hat eine Lithiumintoxikation?
        • Symptoms of lithium toxicity
        Lithium toxicity symptoms
        """
        XCTAssertEqual(HippoService.parseVariants(text, original: "Welche Symptome hat eine Lithiumintoxikation?"),
                       ["Symptome der Lithiumintoxikation", "Anzeichen einer Lithiumvergiftung", "Symptoms of lithium toxicity"])
    }
}

