# Road report server

Drivers' reports of police, crashes, hazards, closed roads and construction. A Cloudflare Worker with a D1 database, sized for
the free plan (100,000 requests and 100,000 rows written a day; past a limit requests fail, nothing is billed).

Deployed. Its address is not in this repository, because a workers.dev address names the account.

## Deploy (first time; later changes need only the last line)
    npx wrangler d1 create lowbridge-reports          # put the printed database_id in wrangler.toml
    npx wrangler d1 execute lowbridge-reports --remote --file=schema.sql
    openssl rand -hex 32 | npx wrangler secret put SECRET
    npx wrangler deploy
Then write the printed address into `app/Lowbridge/Lowbridge/MapAssets/report-server.txt` (git ignores it) before building the app.

## Test
    node --test

## What is stored
A report: kind, place, heading, times and counts. No account, device id, name or trip. Sender addresses are never stored: a
keyed hash stops one sender voting twice on one report (deleted with the report) and counts requests for one hour. Request
logging is off. Reports are deleted after they expire.

## Limits of the checks
The server cannot prove a phone was where it says. The app only reports the phone's own position, but someone who writes their
own client can send anything; rate limits slow that down and two "gone" answers remove a false report. Drivers behind one
carrier address count as one voter.
