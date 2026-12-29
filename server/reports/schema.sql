-- Road reports. No account, no device id, no trip: a report is a kind, a place, a heading and times, and it is deleted once expired.
CREATE TABLE IF NOT EXISTS reports (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  lat REAL NOT NULL,
  lon REAL NOT NULL,
  course REAL,               -- degrees from north; null when the phone had none
  tile TEXT NOT NULL,        -- 0.1 degree square, the unit of reading
  created INTEGER NOT NULL,  -- seconds
  seen INTEGER NOT NULL,     -- the latest time a driver said it was there
  expires INTEGER NOT NULL,
  yes INTEGER NOT NULL DEFAULT 0,  -- other drivers who said it is there
  no INTEGER NOT NULL DEFAULT 0,   -- drivers who said it is gone
  undo TEXT NOT NULL         -- lets the reporter's phone take it back
);
CREATE INDEX IF NOT EXISTS reports_tile ON reports (tile, expires);
CREATE INDEX IF NOT EXISTS reports_expires ON reports (expires);
-- One vote per driver per report. `voter` is a keyed hash of the report id and the sender's address, so it cannot be matched
-- across reports, and it goes when the report goes.
CREATE TABLE IF NOT EXISTS votes (report TEXT NOT NULL, voter TEXT NOT NULL, PRIMARY KEY (report, voter));
-- Rate limits: a keyed hash of the address and the hour, gone after that hour.
CREATE TABLE IF NOT EXISTS limits (key TEXT PRIMARY KEY, n INTEGER NOT NULL, expires INTEGER NOT NULL);
