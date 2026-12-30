import Testing

@testable import CoreFormats

@Suite struct FormatErrorTests {
    @Test func saysItsWordsAsTheyAre() {
        #expect(FormatError("This .LPS file contains no readable points.").description == "This .LPS file contains no readable points.")
    }
}
