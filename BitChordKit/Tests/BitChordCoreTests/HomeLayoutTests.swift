import XCTest
@testable import BitChordCore

final class HomeLayoutTests: XCTestCase {
    private func sections(_ titles: String...) -> [HomeLayout.Section] {
        titles.map { HomeLayout.Section(key: HomeLayout.shelfKey($0), title: $0) }
    }

    func testASectionNotArrangedYetGoesWhereTheFeedHasIt() {
        let saved = HomeLayout(sections: sections("Trending", "Listen again", "Albums"))
        let today = sections("Listen again", "Year end bangers", "Albums", "Trending")
        XCTAssertEqual(saved.arranged(today).map(\.title), ["Trending", "Listen again", "Year end bangers", "Albums"])
    }

    func testANewFirstSectionLeads() {
        let saved = HomeLayout(sections: sections("Listen again", "Albums"))
        XCTAssertEqual(saved.arranged(sections("New", "Listen again", "Albums")).map(\.title), ["New", "Listen again", "Albums"])
    }

    func testSectionsNamedAfterSomebodyAreOne() {
        let above = HomeLayout.shelfKey("The Weeknd", subtitle: "SIMILAR TO")
        XCTAssertEqual(above, HomeLayout.shelfKey("Harris Jayaraj", subtitle: "Similar to"))
        XCTAssertEqual(above, HomeLayout.shelfKey("Similar to Anirudh"))
        XCTAssertEqual(HomeLayout.familyTitle(above), "Similar to…")
        XCTAssertNil(HomeLayout.familyTitle(HomeLayout.shelfKey("Albums for you")))
    }

    func testMovingTodaysSectionsKeepsThePlaceOfOneThatIsAway() {
        let all = sections("A", "Away", "B", "C")
        let moved = sections("C", "A", "B")
        XCTAssertEqual(HomeLayout.reordered(all, shown: moved).map(\.title), ["C", "Away", "A", "B"])
    }
}
