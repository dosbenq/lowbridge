# Route request / response

**Status: DRAFT.** Stub for discussion; names and units may change.

## Request

| Field | Type | Notes |
|---|---|---|
| origin | lat, lon | WGS84 degrees |
| destination | lat, lon | WGS84 degrees |
| vehicle.height_m | number | metres |
| vehicle.weight_kg | number | gross weight |
| vehicle.width_m | number | metres |
| vehicle.length_m | number | metres |
| departure_time | ISO 8601 | local time with offset; drives time-conditional restrictions |

## Response

| Field | Type | Notes |
|---|---|---|
| polyline | list of lat, lon | route geometry |
| distance_m | number | metres |
| duration_s | number | seconds |
| maneuvers | list | each: instruction, position, distance_m |
| lane_guidance | list | per maneuver: lanes and which are valid |
| warnings | list | e.g. inferred restriction, unverified clearance, no legal route found |

Routes are best effort. Predicted or inferred restrictions may only make a route more
cautious; they never open a road the map closes.
