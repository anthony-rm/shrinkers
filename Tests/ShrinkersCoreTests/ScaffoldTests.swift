import Testing
@testable import ShrinkersCore

@Test func packageIsWired() {
    #expect(!ShrinkersVersion.current.isEmpty)
}
