import XCTest
@testable import LowbridgeVoice

// Phrases from trip_request.md, the issue 115 scope comment, the dev set (tests/voice/dev_requests.jsonl) and new
// ones. No gate sentence (tests/voice/requests.jsonl) is used as a test; the gate set was read before the rules were written (results/m7/LB-080.md).
final class TimeRulesTests: XCTestCase {
    func times(_ s: String) -> SpokenTimes { TimeRules.extract(s).times }

    func testNoTimeWhenNoneIsSaid() {
        for s in ["take me to Lake Johnson", "go to Fairy Eyes Creek Greenway", "find me the closest pharmacy, uh, I need it now",
                  "I've got 30 miles left, take me to Wilson and get me gas on the way", "my car says 80 miles of range, going to Greensboro",
                  "I'm driving a 15 foot box truck, 10 foot 8 tall, to the Lowe's in Cary",
                  "take me to Holly Springs and a fast food place within 5 miles of the route", "swing by a Dunkin' on the way to Wake Forest",
                  "directions to the airport, gate 4", "take me to Five Points", "meet me at 5 Points in Raleigh",
                  "stop at 2 gas stations", "I'm at 40 miles of range", "take me to the Lowe's in Cary"] {
            XCTAssertEqual(times(s), SpokenTimes(), s)
        }
    }

    func testScopeExamples() {
        XCTAssertEqual(times("arrive by 7:30 for a show at the Carolina Theatre"), SpokenTimes(arriveBy: "19:30"))
        XCTAssertEqual(times("leave at 6 pm and take me to Durham"), SpokenTimes(departAt: "18:00"))
        XCTAssertEqual(times("take me to Cary in 20 minutes"), SpokenTimes(arriveInMin: 20))
        XCTAssertEqual(times("get me there by 8 PM"), SpokenTimes(arriveBy: "20:00"))
    }

    func testDevSetPhrases() {
        XCTAssertEqual(times("I need to be at the Carolina Theatre by 6:45 this evening"), SpokenTimes(arriveBy: "18:45"))
        XCTAssertEqual(times("get me to Duke Chapel by 10 AM tomorrow morning"), SpokenTimes(arriveBy: "10:00"))
        XCTAssertEqual(times("I want to leave at 4 PM and drive to Chatham Park"), SpokenTimes(departAt: "16:00"))
        XCTAssertEqual(times("leave in 15 minutes, going to Pinehurst, with a Panera on the way"), SpokenTimes(departInMin: 15))
        XCTAssertEqual(times("get me to the airport by 5, actually make that 5:45 in the evening"), SpokenTimes(arriveBy: "17:45"))
        XCTAssertEqual(times("from Apex, be at the Raleigh Convention Center in 12 minutes"), SpokenTimes(arriveInMin: 12))
        XCTAssertEqual(times("actually I'll leave in 10 minutes"), SpokenTimes(departInMin: 10))
    }

    func testMeridiemRules() {
        XCTAssertEqual(times("be at the office by 8"), SpokenTimes(arriveBy: "08:00"))           // 7 to 11 -> AM
        XCTAssertEqual(times("be at the office by 3"), SpokenTimes(arriveBy: "15:00"))           // 1 to 6 -> PM
        XCTAssertEqual(times("get me to the arena by 8 for the concert"), SpokenTimes(arriveBy: "20:00"))
        XCTAssertEqual(times("get me to the arena by 8 tonight"), SpokenTimes(arriveBy: "20:00"))
        XCTAssertEqual(times("I need to be at the market at, um, 10 in the morning"), SpokenTimes(arriveBy: "10:00"))
        XCTAssertEqual(times("leave at 7 AM and be at the lake by 8:15"), SpokenTimes(arriveBy: "08:15", departAt: "07:00"))
        XCTAssertEqual(times("leave at 5:30pm, be at the stadium by 6"), SpokenTimes(arriveBy: "18:00", departAt: "17:30"))
        XCTAssertEqual(times("be there by noon"), SpokenTimes(arriveBy: "12:00"))
        XCTAssertEqual(times("leave at midnight"), SpokenTimes(departAt: "00:00"))
        XCTAssertEqual(times("be there by 12 AM"), SpokenTimes(arriveBy: "00:00"))
        XCTAssertEqual(times("be there by 18:30"), SpokenTimes(arriveBy: "18:30"))
        XCTAssertEqual(times("be there by 9 p.m."), SpokenTimes(arriveBy: "21:00"))
        XCTAssertEqual(times("be there by seven thirty tonight"), SpokenTimes(arriveBy: "19:30"))
    }

    func testDepartVersusArrive() {
        XCTAssertEqual(times("leaving from the hotel at 9:15 AM, take me to the museum"), SpokenTimes(departAt: "09:15"))
        XCTAssertEqual(times("head out at 6:20 pm to the beach"), SpokenTimes(departAt: "18:20"))
        XCTAssertEqual(times("I want to be at the gym before 6 AM"), SpokenTimes(arriveBy: "06:00"))
        XCTAssertEqual(times("we leave in half an hour, take me to the zoo"), SpokenTimes(departInMin: 30))
        XCTAssertEqual(times("get me to the zoo in an hour"), SpokenTimes(arriveInMin: 60))
        XCTAssertEqual(times("leave in 2 hours for the coast"), SpokenTimes(departInMin: 120))
        XCTAssertEqual(times("take me to the lake, leave at 4:10 pm, and be there by 5"), SpokenTimes(arriveBy: "17:00", departAt: "16:10"))
    }

    func testCorrections() {
        XCTAssertEqual(times("be at the park by 4, no wait, 4:30 pm"), SpokenTimes(arriveBy: "16:30"))
        XCTAssertEqual(times("leave at 9, I mean 9:30 AM"), SpokenTimes(departAt: "09:30"))
        XCTAssertEqual(times("make it 6:30 instead"), SpokenTimes(arriveBy: "18:30"))
    }

    func testRestRemovesTheTimePhrases() {
        XCTAssertEqual(TimeRules.extract("I need to be at the Carolina Theatre by 6:45 this evening").rest, "I need to be at the Carolina Theatre")
        XCTAssertEqual(TimeRules.extract("leave in 15 minutes, going to Pinehurst, with a Panera on the way").rest,
                       "leave going to Pinehurst, with a Panera on the way")
        XCTAssertEqual(TimeRules.extract("get me to the airport by 5, actually make that 5:45 in the evening").rest, "get me to the airport")
        XCTAssertEqual(TimeRules.extract("take me to Lake Johnson").rest, "take me to Lake Johnson")
    }

    func testJSONKeys() {
        let j = SpokenTimes(arriveBy: "19:30", departInMin: 5).json
        XCTAssertEqual(j["arrive_by"] as? String, "19:30")
        XCTAssertEqual(j["depart_in_min"] as? Int, 5)
        XCTAssertNil(j["depart_at"])
    }
}
