// The server against an in-memory SQLite that answers like D1. Run: node --test (Node 22.5 or later).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { handle, LIFE, PER_HOUR, tileOf } from "../src/worker.js";

const schema = readFileSync(new URL("../schema.sql", import.meta.url), "utf8");
function env() {
  const db = new DatabaseSync(":memory:");
  db.exec(schema);
  const statement = (sql, args = []) => ({
    bind: (...a) => statement(sql, a),
    all: async () => ({ results: db.prepare(sql).all(...args) }),
    first: async () => db.prepare(sql).all(...args)[0] ?? null,
    run: async () => { db.prepare(sql).run(...args); },
  });
  return { SECRET: "test", db, DB: { prepare: (sql) => statement(sql), batch: async (s) => { for (const x of s) await x.run(); } } };
}
async function call(e, now, method, path, body, ip = "1.1.1.1") {
  const r = await handle(new Request("https://x" + path, { method, headers: { "cf-connecting-ip": ip }, body: body && JSON.stringify(body) }), e, now);
  return { status: r.status, ...(await r.json()) };
}
const T = 1_800_000_000, here = { lat: 36.0004, lon: -78.9004, course: 90 };
const tiles = "/v1/reports?tiles=" + tileOf(here.lat, here.lon);
const report = (e, now, kind = "police", ip, at = here) => call(e, now, "POST", "/v1/reports", { kind, ...at }, ip);
const say = (e, now, id, vote, ip) => call(e, now, "POST", `/v1/reports/${id}/votes`, { vote }, ip);

test("a report is listed for its square and expires", async () => {
  const e = env(), made = await report(e, T);
  assert.equal(made.status, 201);
  const seen = (await call(e, T + 60, "GET", tiles)).reports;
  assert.equal(seen.length, 1);
  assert.equal(seen[0].age_s, 60);
  assert.equal(seen[0].yes, 0);
  assert.equal(seen[0].undo, undefined, "the undo token is only for the reporter");
  assert.equal((await call(e, T + LIFE.police + 1, "GET", tiles)).reports.length, 0);
});

test("each kind lasts its own time", async () => {
  const e = env();
  await report(e, T, "police");
  await report(e, T, "construction");
  const later = (await call(e, T + 2 * 3600, "GET", tiles)).reports;
  assert.deepEqual(later.map((r) => r.kind), ["construction"]);
});

test("the same thing reported again is a confirmation, but not by the same driver", async () => {
  const e = env(), first = await report(e, T);
  const again = await report(e, T + 60, "police", "1.1.1.1");
  assert.equal(again.merged, true);
  assert.equal(again.report.yes, 0);
  const other = await report(e, T + 120, "police", "2.2.2.2", { ...here, lat: here.lat + 0.0005 });
  assert.equal(other.merged, true);
  assert.equal(other.report.id, first.report.id);
  assert.equal(other.report.yes, 1);
  const oncoming = await report(e, T + 130, "police", "3.3.3.3", { ...here, course: 270 });
  assert.equal(oncoming.status, 201, "the other direction is another report");
});

test("confirmations renew a report, to three lifetimes at most", async () => {
  const e = env(), id = (await report(e, T)).report.id;
  for (let i = 1; i <= 8; i++) await say(e, T + i * 1000, id, "yes", `10.0.0.${i}`);
  assert.equal((await call(e, T + 3 * LIFE.police - 1, "GET", tiles)).reports.length, 1);
  assert.equal((await call(e, T + 3 * LIFE.police, "GET", tiles)).reports.length, 0);
});

test("two drivers saying it is gone remove an unconfirmed report; one does not", async () => {
  const e = env(), id = (await report(e, T)).report.id;
  assert.equal((await say(e, T + 10, id, "no", "2.2.2.2")).gone, false);
  assert.equal((await say(e, T + 20, id, "no", "2.2.2.2")).report.no, 1, "one vote each");
  assert.equal((await say(e, T + 30, id, "no", "3.3.3.3")).gone, true);
  assert.equal((await call(e, T + 40, "GET", tiles)).reports.length, 0);
});

test("only the reporter's token takes a report back", async () => {
  const e = env(), made = await report(e, T);
  assert.equal((await call(e, T, "DELETE", `/v1/reports/${made.report.id}?undo=wrong`)).status, 404);
  assert.equal((await call(e, T, "DELETE", `/v1/reports/${made.report.id}?undo=${made.undo}`)).status, 200);
  assert.equal((await call(e, T, "GET", tiles)).reports.length, 0);
});

test("one sender is held to a number of reports an hour", async () => {
  const e = env();
  for (let i = 0; i < PER_HOUR.report; i++) assert.equal((await report(e, T, "hazard", "9.9.9.9", { lat: 30 + i, lon: -90 })).status, 201);
  assert.equal((await report(e, T, "hazard", "9.9.9.9", { lat: 60, lon: -90 })).status, 429);
  assert.equal((await report(e, T + 3600, "hazard", "9.9.9.9", { lat: 60, lon: -90 })).status, 201);
});

test("bad input is refused", async () => {
  const e = env();
  assert.equal((await report(e, T, "dui")).status, 400);
  assert.equal((await call(e, T, "POST", "/v1/reports", { kind: "police", lat: 99, lon: 0 })).status, 400);
  assert.equal((await call(e, T, "GET", "/v1/reports?tiles=x")).status, 400);
  assert.equal((await call(e, T, "GET", "/v1/reports?tiles=" + Array(26).fill("1:1").join(","))).status, 400);
  assert.equal((await say(e, T, "nothing", "yes")).status, 404);
});

test("nothing that names a sender is stored, and expired rows are deleted", async () => {
  const e = env(), id = (await report(e, T, "police", "203.0.113.7")).report.id;
  await say(e, T + 1, id, "yes", "198.51.100.9");
  const dump = () => ["reports", "votes", "limits"].map((t) => JSON.stringify(e.db.prepare(`SELECT * FROM ${t}`).all())).join("");
  assert.ok(!dump().includes("203.0.113.7") && !dump().includes("198.51.100.9"));
  await report(e, T + 2 * 86400, "crash", "4.4.4.4", { lat: 10, lon: 10 });
  assert.equal(e.db.prepare("SELECT count(*) AS n FROM reports").get().n, 1);
  assert.equal(e.db.prepare("SELECT count(*) AS n FROM votes").get().n, 1);
});
