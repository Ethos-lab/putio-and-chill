import Testing
@testable import AMDBKit

@Suite struct SizeLimitTests {
    @Test func everyWholeGigabyteHasItsPlace() {
        var last = -1.0
        for size in 1...80 {
            let position = SizeLimit.position(of: Double(size))
            #expect(position > last && position < 1)
            last = position
        }
        #expect(SizeLimit.position(of: 1) == 0 && SizeLimit.position(of: nil) == 1)
        // Up to 20 GB the bar itself reaches every one of them, marks or not.
        for size in 1...20 { #expect(SizeLimit.limit(at: SizeLimit.position(of: Double(size))) == Double(size)) }
    }

    @Test func locksOnToMarks() {
        for mark in SizeLimit.marks {
            let place = SizeLimit.position(of: mark)
            #expect(SizeLimit.limit(at: place - 0.011) == mark && SizeLimit.limit(at: place + 0.011) == mark)
        }
        #expect(SizeLimit.limit(at: 1) == nil && SizeLimit.limit(at: 0.97) == nil && SizeLimit.limit(at: 7) == nil)
        #expect(SizeLimit.limit(at: 0) == 1 && SizeLimit.limit(at: -3) == 1)
    }

    @Test func oneAtATime() {
        #expect(SizeLimit.more(than: 10) == 11 && SizeLimit.less(than: 10) == 9)
        #expect(SizeLimit.more(than: 80) == nil && SizeLimit.more(than: nil) == nil && SizeLimit.less(than: nil) == 80)
        #expect(SizeLimit.less(than: 1) == 1)
        // A size saved by the web app or an older build.
        #expect(SizeLimit.more(than: 7.5) == 8 && SizeLimit.less(than: 7.5) == 7 && SizeLimit.less(than: 500) == 80)
        #expect(SizeLimit.text(10) == "10 GB" && SizeLimit.text(nil) == "No limit")
    }
}
