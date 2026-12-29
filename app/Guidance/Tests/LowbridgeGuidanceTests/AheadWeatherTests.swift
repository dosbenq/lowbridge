import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

/// Weather and low sun along a route. The service's answers are samples in its documented shape, not recordings.
final class AheadWeatherTests: XCTestCase {
    func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    /// A straight road from (36, -79): `km` long toward `bearing`, at 100 km/h, one maneuver at each end.
    func route(km: Double, bearing: Double = 0, exits: [(km: Double, ref: String)] = []) -> Route {
        let n = max(Int(km), 1)
        let coords = (0...n).map { i -> [Double] in
            let m = km * 1000 * Double(i) / Double(n), b = bearing * .pi / 180
            return [-79 + m * sin(b) / (111_320 * cos(36 * .pi / 180)), 36 + m * cos(b) / 111_320]
        }
        var cuts = [0.0] + exits.map(\.km) + [km]
        cuts = Array(Set(cuts)).sorted()
        let mans = cuts.indices.map { i -> String in
            let len = i + 1 < cuts.count ? (cuts[i + 1] - cuts[i]) * 1000 : 0
            let ref = exits.first { $0.km == cuts[i] }?.ref ?? ""
            return #"{"type":"\#(i == 0 ? "depart" : i == cuts.count - 1 ? "arrive" : "off_ramp")","location":{"lat":36,"lon":-79},"geometry_index":0,"bearing_before_deg":0,"bearing_after_deg":0,"distance_m":\#(len),"duration_s":\#(len / 1000 * 36),"street_name":"","ref":"","destination":"","destination_ref":"","exit_ref":"\#(ref)","instruction":"","road":"I-40","distance_before_m":0}"#
        }.joined(separator: ",")
        let json = #"{"distance_m":\#(km * 1000),"duration_s":\#(km * 36),"geometry":{"type":"LineString","coordinates":\#(coords)},"snapped_origin":{"lat":36,"lon":-79},"snapped_destination":{"lat":36,"lon":-79},"maneuvers":[\#(mans)],"warnings":[]}"#
        return try! JSONDecoder().decode(Route.self, from: Data(json.utf8))
    }

    func hour(_ short: String, p: Double = 80, t: Double = 60, wind: Double = 5, from: String = "2026-12-29T00:00:00Z", hours: Double = 48) -> ForecastHour {
        ForecastHour(start: utc(from), end: utc(from).addingTimeInterval(hours * 3600), temperature_F: t, precipitation: p, wind_mph: wind, short: short)
    }

    // MARK: sun

    func testTheSunIsWhereTheAlmanacSaysItIs() {
        // Durham on 29 December: sunrise about 12:25 UTC toward the south-east, sunset about 22:10 UTC toward the south-west.
        let noon = SunPosition.at(utc("2026-12-29T17:18:00Z"), latitude: 36, longitude: -78.9)
        XCTAssertEqual(noon.azimuth, 180, accuracy: 2)
        XCTAssertEqual(noon.elevation, 90 - 36 - 23.2, accuracy: 0.6)
        let evening = SunPosition.at(utc("2026-12-29T21:45:00Z"), latitude: 36, longitude: -78.9)
        XCTAssertEqual(evening.azimuth, 238, accuracy: 4)
        XCTAssertEqual(evening.elevation, 4, accuracy: 2)
        let morning = SunPosition.at(utc("2026-12-29T13:00:00Z"), latitude: 36, longitude: -78.9)
        XCTAssertEqual(morning.azimuth, 124, accuracy: 4)
        XCTAssertGreaterThan(morning.elevation, 0)
        XCTAssertLessThan(SunPosition.at(utc("2026-12-29T05:00:00Z"), latitude: 36, longitude: -78.9).elevation, -30)
    }

    func testLowSunCountsOnlyWhenDrivingTowardIt() {
        let dusk = utc("2026-12-29T21:30:00Z")
        let toward = AheadWeather.sun(RouteTimeline(route: route(km: 20, bearing: 238)), traveled_m: 0, departure: dusk)
        XCTAssertEqual(toward.count, 1)
        XCTAssertEqual(toward.first?.from_m ?? -1, 0, accuracy: 200)
        XCTAssertGreaterThan(toward.first?.sun_s ?? 0, 600)
        XCTAssertTrue(AheadWeather.sun(RouteTimeline(route: route(km: 20, bearing: 58)), traveled_m: 0, departure: dusk).isEmpty, "the sun is behind")
        XCTAssertTrue(AheadWeather.sun(RouteTimeline(route: route(km: 20, bearing: 238)), traveled_m: 0, departure: utc("2026-12-29T17:00:00Z")).isEmpty, "high at noon")
    }

    func testLowSunThatComesLaterIsTimedToTheArrival() {
        // left at 20:00 UTC going west-south-west: the sun is only low once the clock reaches it
        let t = RouteTimeline(route: route(km: 250, bearing: 238))
        let e = AheadWeather.sun(t, traveled_m: 0, departure: utc("2026-12-29T20:00:00Z"))
        XCTAssertEqual(e.count, 1)
        XCTAssertEqual(t.time(at: e[0].from_m), 3600, accuracy: 2400)
        XCTAssertGreaterThan(t.time(at: e[0].from_m), 1200)
    }

    func testAnOvercastSkyHidesTheLowSun() {
        let t = RouteTimeline(route: route(km: 20, bearing: 238)), dusk = utc("2026-12-29T21:30:00Z")
        let samples = AheadWeather.samples(t, traveled_m: 0)
        let cloudy = samples.map { _ in PlaceForecast?(PlaceForecast(hours: [hour("Cloudy", p: 10)], alerts: [])) }
        XCTAssertTrue(AheadWeather.sun(t, traveled_m: 0, departure: dusk, samples: samples, forecasts: cloudy).isEmpty)
        let clear = samples.map { _ in PlaceForecast?(PlaceForecast(hours: [hour("Mostly Cloudy", p: 10)], alerts: [])) }
        XCTAssertEqual(AheadWeather.sun(t, traveled_m: 0, departure: dusk, samples: samples, forecasts: clear).count, 1)
    }

    // MARK: timeline and samples

    func testAStopDelaysWhatComesAfterIt() {
        var r = route(km: 100, exits: [(50, "")])
        r.maneuvers[1].type = "arrive_waypoint"
        let t = RouteTimeline(route: r)
        XCTAssertEqual(t.time(at: 50_000), 1800, accuracy: 1)
        XCTAssertEqual(t.time(at: 100_000), 3600 + RouteTimeline.dwell_s, accuracy: 1)
        XCTAssertEqual(t.distance(at: 1900), 50_000, accuracy: 1)
    }

    func testSamplesAreAtFixedPlacesFromTheStartAndCapped() {
        let t = RouteTimeline(route: route(km: 200))
        XCTAssertEqual(AheadWeather.samples(t, traveled_m: 0).map(\.at_m), [0, 40_000, 80_000, 120_000, 160_000, 200_000])
        XCTAssertEqual(AheadWeather.samples(t, traveled_m: 90_000).map(\.at_m), [80_000, 120_000, 160_000, 200_000])
        let far = AheadWeather.samples(RouteTimeline(route: route(km: 4000)), traveled_m: 0)
        XCTAssertLessThanOrEqual(far.count, AheadWeather.maxSamples)
        XCTAssertEqual(far.last?.at_m ?? 0, 1_200_000, accuracy: 1000)  // 12 hours at 100 km/h
    }

    // MARK: weather

    func testWhatAForecastHourMeans() {
        func kinds(_ h: ForecastHour, tall: Bool = false) -> [WeatherKind] { WeatherKind.of(h, tall: tall) }
        XCTAssertEqual(kinds(hour("Slight Chance Rain Showers", p: 20)), [])
        XCTAssertEqual(kinds(hour("Rain Showers Likely", p: 60)), [.rain])
        XCTAssertEqual(kinds(hour("Heavy Rain", p: 90)), [.heavyRain])
        XCTAssertEqual(kinds(hour("Showers And Thunderstorms Likely", p: 70)), [.thunderstorm])
        XCTAssertEqual(kinds(hour("Chance Freezing Rain", p: 30, t: 30)), [.ice])
        XCTAssertEqual(kinds(hour("Snow Showers", p: 50, t: 28)), [.snow])
        XCTAssertEqual(kinds(hour("Patchy Fog", p: 0)), [.fog])
        XCTAssertEqual(kinds(hour("Chance Rain", p: 30, t: 31)), [.freezing])
        XCTAssertEqual(kinds(hour("Sunny", p: 0, wind: 30)), [])
        XCTAssertEqual(kinds(hour("Sunny", p: 0, wind: 30), tall: true), [.wind])
    }

    func testEventsAreTimedToWhenTheCarGetsThere() {
        let t = RouteTimeline(route: route(km: 200, exits: [(118, "270")]))
        let samples = AheadWeather.samples(t, traveled_m: 0)
        let dry = hour("Sunny", p: 0)
        // rain from 13:00 to 14:00 only, everywhere: the car meets it between 1 and 2 hours in
        let forecast = PlaceForecast(hours: [hour("Sunny", p: 0, from: "2026-12-29T12:00:00Z", hours: 1),
                                             hour("Heavy Rain", from: "2026-12-29T13:00:00Z", hours: 1),
                                             hour("Sunny", p: 0, from: "2026-12-29T14:00:00Z", hours: 6)], alerts: [])
        let e = AheadWeather.events(t, samples: samples, forecasts: samples.map { _ in forecast }, departure: utc("2026-12-29T12:00:00Z"), tall: false)
        XCTAssertEqual(e.map(\.kind), [.weather(.heavyRain)])
        XCTAssertEqual(e[0].from_m, 100_000)  // half way between the sample at 80 km (still dry) and the one at 120 km
        XCTAssertEqual(e[0].to_m, 180_000)
        XCTAssertEqual(AheadText.when(e[0], t, maneuvers: route(km: 200, exits: [(96, "270")]).maneuvers, traveled_m: 0, driving: false),
                       "about 1 h into the drive, near Exit 270")
        XCTAssertEqual(AheadText.when(e[0], t, maneuvers: [], traveled_m: 90_000, driving: true), "in about 5 min")
        XCTAssertEqual(AheadText.when(e[0], t, maneuvers: [], traveled_m: 110_000, driving: true), "now")
        XCTAssertNil(AheadWeather.next(e, t, traveled_m: 185_000))
        XCTAssertNotNil(AheadWeather.next(e, t, traveled_m: 0))
        let gap = AheadWeather.events(t, samples: samples, forecasts: samples.map { _ in PlaceForecast(hours: [dry], alerts: []) },
                                      departure: utc("2026-12-29T12:00:00Z"), tall: false)
        XCTAssertTrue(gap.isEmpty)
    }

    func testAlertsThatMatterAndAreInForceThen() {
        let t = RouteTimeline(route: route(km: 30))
        let samples = AheadWeather.samples(t, traveled_m: 0)
        let now = utc("2026-12-29T12:00:00Z")
        let alerts = [WeatherAlert(event: "Flood Warning", onset: now, ends: now.addingTimeInterval(7200)),
                      WeatherAlert(event: "Winter Storm Watch", onset: now, ends: nil),
                      WeatherAlert(event: "Small Craft Advisory", onset: now, ends: nil),
                      WeatherAlert(event: "Dense Fog Advisory", onset: now.addingTimeInterval(86400), ends: nil)]
        let e = AheadWeather.events(t, samples: samples, forecasts: samples.map { _ in PlaceForecast(hours: [], alerts: alerts) }, departure: now, tall: false)
        XCTAssertEqual(e.map(\.kind), [.alert("Flood Warning")])
    }

    func testTheSummaryPutsWarningsFirstAndSaysEachThingOnce() {
        let e = [AheadEvent(kind: .sun, from_m: 0, to_m: 10, sun_s: 100), AheadEvent(kind: .weather(.rain), from_m: 5, to_m: 10),
                 AheadEvent(kind: .weather(.rain), from_m: 500, to_m: 600), AheadEvent(kind: .alert("Flood Warning"), from_m: 90, to_m: 100)]
        XCTAssertEqual(AheadWeather.summary(e).map(\.kind), [.alert("Flood Warning"), .weather(.rain), .sun])
    }

    // MARK: asking the service

    actor Asked {
        var urls: [String] = []
        func add(_ u: URL) { urls.append(u.absoluteString) }
    }

    static func answer(_ url: URL) -> Data {
        let s = url.absoluteString
        if s.contains("/points/") { return Data(#"{"properties":{"forecastHourly":"https://api.weather.gov/gridpoints/RAH/1,2/forecast/hourly"}}"#.utf8) }
        if s.contains("/alerts/") { return Data(#"{"features":[{"properties":{"event":"Dense Fog Advisory","onset":"2026-12-29T05:00:00-05:00","ends":null,"expires":"2026-12-29T11:00:00-05:00"}}]}"#.utf8) }
        return Data(#"{"properties":{"periods":[{"startTime":"2026-12-29T07:00:00-05:00","endTime":"2026-12-29T08:00:00-05:00","temperature":31,"temperatureUnit":"F","probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":null},"windSpeed":"10 to 20 mph","shortForecast":"Patchy Fog"}]}}"#.utf8)
    }

    func testOnlyARoundedPlaceIsSentAndOnce() async {
        let asked = Asked()
        let loader = ForecastLoader(fetch: { url in await asked.add(url); return Self.answer(url) })
        let p = [GeoPoint(latitude: 36.01234, longitude: -78.91876), GeoPoint(latitude: 35.98765, longitude: -78.94)]
        let got = await loader.forecasts(p)
        let urls = await asked.urls
        XCTAssertEqual(urls.sorted(), ["https://api.weather.gov/alerts/active?point=36.0,-78.9",
                                       "https://api.weather.gov/gridpoints/RAH/1,2/forecast/hourly",
                                       "https://api.weather.gov/points/36.0,-78.9"])
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got[0], got[1])
        XCTAssertEqual(got[0]?.hours.first?.wind_mph, 20)
        XCTAssertEqual(got[0]?.hours.first?.precipitation, 0)
        XCTAssertEqual(got[0]?.alerts.first?.ends, utc("2026-12-29T16:00:00Z"))
        _ = await loader.forecasts(p)
        let again = await asked.urls
        XCTAssertEqual(again.count, 3, "still fresh")
    }

    func testNoConnectionGivesNothingAndStopsAsking() async {
        struct Offline: Error {}
        let asked = Asked()
        let loader = ForecastLoader(fetch: { url in await asked.add(url); throw Offline() })
        let got = await loader.forecasts((0..<12).map { GeoPoint(latitude: 36 + Double($0), longitude: -79) })
        XCTAssertEqual(got.compactMap { $0 }.count, 0)
        XCTAssertEqual(got.count, 12)
        let n = await asked.urls.count
        XCTAssertLessThanOrEqual(n, 2 * ForecastLoader.atOnce)
    }

    func testAForecastAddressElsewhereIsNotFollowed() {
        XCTAssertNil(ForecastLoader.hourlyURL(Data(#"{"properties":{"forecastHourly":"https://example.com/x"}}"#.utf8)))
        XCTAssertNil(ForecastLoader.hourlyURL(Data("not json".utf8)))
    }
}
