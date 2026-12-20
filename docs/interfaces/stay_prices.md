# Stay prices (estimates and booking links)

**Status: PL-11.** Package `app/StayPrices`, library `LowbridgeStayPrices`, Foundation only, no network calls.

> **These are rough estimates from general knowledge, not live prices.** Every record in the bundled data and every
> value the API returns carries `isEstimate: true` and `source: "rough estimate, not live prices"`. Do not show a band
> as a quote. Booking links open the provider's own search; the prices there are the real ones.

## Data

`Sources/LowbridgeStayPrices/Resources/stayprices.json`, schema `lowbridge.stayprices.v1`.

- 9 regions: the US Census divisions (`new-england`, `middle-atlantic`, `east-north-central`, `west-north-central`,
  `south-atlantic`, `east-south-central`, `west-south-central`, `mountain`, `pacific`). These are not the state-level
  region ids in [regions.md](regions.md) (those are map downloads), so the two do not line up one to one.
- 5 stay types: `campground`, `budget-motel`, `midrange-hotel`, `upscale-hotel`, `vacation-rental`.
- 2 seasons: `off-season`, `peak`.
- 90 records: nightly USD `low` / `typical` / `high`, always low <= typical <= high.

How the numbers were made: a national baseline per type and season, times a rough division factor, rounded to $5.
They are hand-set round numbers, not measured prices, and they have not been checked against any source.

Decoding rejects any record whose `isEstimate` is not `true`.

## Swift API

```swift
import LowbridgeStayPrices

// Estimate band for a region, type and season. nil only if the bundled table lacks the record.
StayPrices.estimate(region: .pacific, type: .midrangeHotel, season: .peak)
// -> StayPriceBand(low:, typical:, high:, currency: "USD", isEstimate: true, source: "rough estimate, not live prices", ...)

// Coordinate to US Census division. nil outside the 50 states and DC.
StayPrices.region(forLat: 35.78, lon: -78.64)   // .southAtlantic

// Booking deep links (no affiliate ids, every value percent-encoded).
let dates = StayDates(checkIn: StayDay(year: 2027, month: 6, day: 1)!, checkOut: StayDay(year: 2027, month: 6, day: 4)!)!
BookingLinks.url(for: .booking, place: .name("Lake Tahoe, CA & NV"), dates: dates)   // URL or nil
BookingLinks.url(for: .hotels, place: .coordinate(lat: 35.78, lon: -78.64), dates: dates)
BookingLinks.all(place: .name("Asheville"), dates: dates)   // [(BookingProvider, URL)]
BookingLinks.encode("Lake Tahoe, CA & NV")                  // "Lake%20Tahoe%2C%20CA%20%26%20NV"
```

Types:

- `StayPriceBand`: `region`, `type`, `season`, `low`, `typical`, `high` (Int, USD per night), `currency`, `isEstimate`, `source`.
  `isOrdered` is true when low <= typical <= high.
- `StayRegion`, `StayType`, `StaySeason`: string raw values as listed above.
- `StayDay(year:month:day:)`: a calendar day, no time zone; `nil` for impossible dates. `iso` gives `YYYY-MM-DD`.
- `StayDates(checkIn:checkOut:)`: `nil` unless check-out is after check-in.
- `StayPlace`: `.coordinate(lat:lon:)` or `.name(String)`. Empty names and out-of-range coordinates give `nil` links.
- `BookingProvider`: `booking`, `airbnb`, `hotels`, `hipcamp`, `recreationGov`.

## Region accuracy

`region(forLat:lon:)` checks the point lies inside one of three coarse boxes (contiguous US, Alaska, Hawaii), then picks
the nearest of about 50 approximate state centres and returns that state's division. It is not a boundary test.
A point near a state line can get the neighbouring state's division, and a point near the edge of a large state
(for example far west Texas, which sits nearer New Mexico's centre) can land in the wrong division. Good enough to pick a
price band; do not use it for anything that needs the exact border.

## Booking link templates

Templates are built from what each site is believed to accept. **They were not checked against the live sites** (no
browsing was done for this work), so confirm the parameter names before relying on a link.

| Provider | Host | Place parameter | Date parameters |
|---|---|---|---|
| Booking.com | www.booking.com `/searchresults.html` | `ss` (name) or `latitude`/`longitude` | `checkin`, `checkout` |
| Airbnb | www.airbnb.com `/s/homes` | `query` (name, or `lat,lon` text) | `checkin`, `checkout` |
| Hotels.com | www.hotels.com `/Hotel-Search` | `destination` (name) or `latLong` | `startDate`, `endDate` |
| Hipcamp | www.hipcamp.com `/search` | `query` (name, or `lat,lon` text) | `check_in`, `check_out` |
| Recreation.gov | www.recreation.gov `/search` | `q` (name, or `lat,lon` text) | `arrive`, `depart` |

Dates are `YYYY-MM-DD`. Values are percent-encoded with RFC 3986 unreserved characters left as they are. Coordinates
are written to five decimal places. No affiliate, tracking or user ids are added.

## Tests

`swift test` in `app/StayPrices`: lookup, every region/type/season present, band ordering, every record `isEstimate`
with the source note, rejection of a non-estimate record, region lookup for cities and outside-US points, URL
encoding, per-provider host and no affiliate parameter, and date validation.
