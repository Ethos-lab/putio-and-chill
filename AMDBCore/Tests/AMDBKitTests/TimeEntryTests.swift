import Foundation
import Testing
@testable import AMDBKit

/// Go to Time: what the viewer types, in seconds.
@Suite struct TimeEntryTests {
    @Test(arguments: [
        ("1:05:30", 3930.0),
        ("65:30", 3930),
        ("45", 2700),
        ("1h5m", 3900),
        ("1h 5m 30s", 3930),
        ("5m", 300),
        ("90s", 90),
        ("  1:05:30  ", 3930),
        ("0:00:00", 0),
        ("0", 0),
        ("2:05", 125),
        ("1H 5M", 3900),
        ("2h", 7200),
        ("90m", 5400),
        ("00:59", 59),
    ])
    func valid(_ text: String, _ seconds: Double) {
        #expect(TimeEntry.seconds(from: text) == seconds, "\(text)")
    }

    @Test(arguments: ["", "   ", "abc", "1:60:00", "1:05:60", "65:60", "-5", "-1:00", "1:2:3:4", "1:", ":30", "1::30",
                      "1.5", "5x", "h", "1h5", "5m 1h", "1:05:30s", "1 2"])
    func invalid(_ text: String) {
        #expect(TimeEntry.seconds(from: text) == nil, "\(text)")
    }
}
