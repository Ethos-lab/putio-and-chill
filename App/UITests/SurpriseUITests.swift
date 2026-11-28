import XCTest

@MainActor
final class SurpriseUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// Full-screen Surprise me: shuffle, swap in an alternative, open it.
    func testShuffleChooseAlternativeAndOpen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "surprise"]
        app.launch()
        let shuffle = app.buttons["Shuffle"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Not feeling it?"].exists)
        shuffle.tap()
        sleep(2)

        // One of the strip's alternatives on screen (Home, behind the page, has buttons of the same titles).
        let strip = app.otherElements["surprise-alternatives"]
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        let wanted = NSPredicate(format: "label IN %@", ["Arrival", "Parasite", "Past Lives", "Oppenheimer"])
        // Wholly on screen, by its frame: `isHittable` fails the test on a card scrolled out past the edge (no hit point)
        // instead of saying no.
        let screen = app.windows.firstMatch.frame
        func whollyOnScreen() -> XCUIElement? {
            strip.buttons.matching(wanted).allElementsBoundByIndex.first { screen.contains($0.frame) }
        }
        var onScreen = whollyOnScreen()
        // The strip shows two at a time on a phone: shuffle until one of them is among those.
        for _ in 0..<8 where onScreen == nil {
            shuffle.tap()
            sleep(2)
            onScreen = whollyOnScreen()
        }
        let alternative = try XCTUnwrap(onScreen, "one of them is on screen")
        let name = alternative.label
        alternative.tap()
        // Tonight's pick shows its title as text, or as its logo image when TMDB has one.
        let pick = app.descendants(matching: .any).matching(NSPredicate(
            format: "(label ==[c] %@ OR label ==[c] %@) AND elementType != %d", name, name.uppercased(), XCUIElement.ElementType.button.rawValue)).firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 5), "picked alternative becomes tonight's pick")

        app.buttons["Watch This"].tap()
        // The title page: its logo (or title) and its own Back button.
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 10))
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Shuffle"].exists, "surprise page closes and the title page opens")
    }

    /// Blast from the past, beside Surprise me on Home: a pick from the (demo) IMDb ratings, with what the user did.
    func testBlastFromThePastPicksSomethingWatched() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoIMDb"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Surprise Me'")).firstMatch.waitForExistence(timeout: 20))
        let blast = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Blast from the Past'")).firstMatch
        XCTAssertTrue(blast.exists)
        attach("1-home-card")
        blast.tap()
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'You rated it'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), "the pick says how the user rated it")
        XCTAssertTrue(app.buttons["Watch Again"].exists)
        XCTAssertTrue(app.staticTexts["BLAST FROM THE PAST"].exists || app.buttons["Shuffle"].exists)
        attach("2-blast")
    }

    /// "Seen it" replaces the pick and it's not among the alternatives; Shuffle sits at the bottom trailing corner,
    /// under "Not feeling it?".
    func testSeenItAndAFixedShuffle() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "surprise"]
        app.launch()
        let shuffle = app.buttons["Shuffle"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 20))
        let pick = app.descendants(matching: .any).matching(identifier: "surprise-pick").firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        let before = pick.label
        let stripTitle = app.staticTexts["Not feeling it?"]
        XCTAssertTrue(stripTitle.waitForExistence(timeout: 10))
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(shuffle.frame.minY, stripTitle.frame.maxY + 90, "below the strip")
        XCTAssertGreaterThan(shuffle.frame.maxX, window.maxX - 120, "at the trailing edge")
        let place = shuffle.frame
        attach("surprise-before-seen-it")
        app.buttons["Seen it"].firstMatch.tap()
        sleep(2)
        XCTAssertNotEqual(pick.label, before, "a seen pick is replaced")
        // Home, behind the page, has buttons of the same titles: only the strip's.
        let strip = app.otherElements["surprise-alternatives"]
        XCTAssertFalse(strip.buttons[before].exists, "and isn't among the alternatives")
        XCTAssertEqual(shuffle.frame, place, "Shuffle doesn't move with the text")
        attach("surprise-seen-it")

        // An alternative's "Seen it" (hold it): it goes from the strip.
        let alternative = strip.buttons.matching(NSPredicate(format: "label IN %@", Self.movies)).firstMatch
        XCTAssertTrue(alternative.waitForExistence(timeout: 5))
        let name = alternative.label
        alternative.press(forDuration: 1.2)
        // The menu's item (the pick's own "Seen it" button is behind it).
        let menuSeen = app.collectionViews.buttons["Seen it"].firstMatch
        XCTAssertTrue(menuSeen.waitForExistence(timeout: 5))
        attach("surprise-alternative-menu")
        menuSeen.tap()
        sleep(2)
        XCTAssertFalse(strip.buttons[name].exists, "a seen alternative leaves the strip")
        XCTAssertNotEqual(pick.label, name)
    }

    /// The IMDb history arrives after the first pick (it takes 6 s, longer than the 3 s wait): the titles it says were
    /// watched leave the pick and "Not feeling it?" once it's in. Its ratings are private: the page says so.
    func testSeenTitlesFromALateHistoryAreTakenOut() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoIMDb", "-demoSlowHistory", "-demoPrivateRatings", "-demoScreen", "surprise"]
        app.launch()
        let pick = app.descendants(matching: .any).matching(identifier: "surprise-pick").firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 20))
        // The demo IMDb history: its first four movies.
        let seen = Array(Self.movies.prefix(4))
        let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Your IMDb ratings are private'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), "the history is in, and it says the ratings are private")
        sleep(2)
        XCTAssertFalse(seen.contains(pick.label), "the pick isn't one the history says was watched: \(pick.label)")
        // Home, behind the page, has buttons of the same titles: only the strip's.
        let strip = app.otherElements["surprise-alternatives"]
        XCTAssertTrue(strip.exists)
        for title in seen {
            XCTAssertFalse(strip.buttons[title].exists, "\(title) isn't among the alternatives")
        }
        attach("surprise-late-history")
        // Shuffling again never offers them either.
        for _ in 0..<3 {
            app.buttons["Shuffle"].tap()
            sleep(2)
            XCTAssertFalse(seen.contains(pick.label), "a shuffle doesn't pick a watched title: \(pick.label)")
            for title in seen { XCTAssertFalse(strip.buttons[title].exists) }
        }
    }

    /// The demo's movies, in order.
    private static let movies = ["Furiosa: A Mad Max Saga", "Dune: Part Two", "Interstellar", "Past Lives", "Oppenheimer",
                                 "Blade Runner 2049", "Arrival", "Heat", "Parasite", "Everything Everywhere All at Once"]

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
