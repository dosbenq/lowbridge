// Road reports from drivers (police, crash, hazard, road closed, construction). Runs on Cloudflare Workers with D1.
// The rules here and in app/Guidance RoadReports.swift are the same; keep the two in step.

// Seconds a report lives after the last driver who saw it. A confirmation renews it, to at most three lifetimes in all.
export const LIFE = { police: 30 * 60, crash: 60 * 60, hazard: 60 * 60, closed: 4 * 3600, construction: 8 * 3600 };
export const SAME_M = 150, SAME_DEG = 60, MAX_TILES = 25, MAX_AGE_AT_SEND = 600;
export const PER_HOUR = { report: 20, vote: 60 };

export const tileOf = (lat, lon) => `${Math.floor(lat * 10)}:${Math.floor(lon * 10)}`;

function meters(a, b) {
  const k = Math.cos((a.lat * Math.PI) / 180);
  return Math.hypot((b.lat - a.lat) * 111320, (b.lon - a.lon) * 111320 * k);
}
const sameWay = (a, b) => a == null || b == null || Math.abs(((a - b + 540) % 360) - 180) <= SAME_DEG;
const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
const gone = (r) => r.no >= 2 && r.no > r.yes;

async function keyed(env, text) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(env.SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(text));
  return [...new Uint8Array(mac)].slice(0, 16).map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function allowed(env, ip, what, now) {
  const hour = Math.floor(now / 3600);
  const key = await keyed(env, `${what}|${hour}|${ip}`);
  const row = await env.DB.prepare(
    "INSERT INTO limits (key, n, expires) VALUES (?1, 1, ?2) ON CONFLICT (key) DO UPDATE SET n = n + 1 RETURNING n"
  ).bind(key, (hour + 1) * 3600).first();
  return row.n <= PER_HOUR[what];
}

async function sweep(env, now) {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM votes WHERE report IN (SELECT id FROM reports WHERE expires <= ?1)").bind(now),
    env.DB.prepare("DELETE FROM reports WHERE expires <= ?1").bind(now),
    env.DB.prepare("DELETE FROM limits WHERE expires <= ?1").bind(now),
  ]);
}

const shown = (r, now) => ({
  id: r.id, kind: r.kind, lat: r.lat, lon: r.lon, course: r.course,
  age_s: Math.max(now - r.created, 0), seen_s: Math.max(now - r.seen, 0), left_s: r.expires - now, yes: r.yes, no: r.no,
});

async function list(env, url, now) {
  const tiles = (url.searchParams.get("tiles") || "").split(",").filter(Boolean);
  if (!tiles.length || tiles.length > MAX_TILES || tiles.some((t) => !/^-?\d{1,4}:-?\d{1,4}$/.test(t))) return json({ error: "tiles" }, 400);
  const marks = tiles.map((_, i) => `?${i + 2}`).join(",");
  const { results } = await env.DB.prepare(`SELECT * FROM reports WHERE tile IN (${marks}) AND expires > ?1 LIMIT 500`).bind(now, ...tiles).all();
  return json({ reports: results.filter((r) => !gone(r)).map((r) => shown(r, now)) });
}

async function vote(env, id, ip, yes, now) {
  const r = await env.DB.prepare("SELECT * FROM reports WHERE id = ?1 AND expires > ?2").bind(id, now).first();
  if (!r) return null;
  const voter = await keyed(env, `voter|${id}|${ip}`);
  const fresh = await env.DB.prepare("INSERT OR IGNORE INTO votes (report, voter) VALUES (?1, ?2) RETURNING report").bind(id, voter).first();
  if (!fresh) return r;  // already heard from this driver
  if (!yes) return env.DB.prepare("UPDATE reports SET no = no + 1 WHERE id = ?1 RETURNING *").bind(id).first();
  const expires = Math.min(Math.max(r.expires, now + LIFE[r.kind]), r.created + 3 * LIFE[r.kind]);
  return env.DB.prepare("UPDATE reports SET yes = yes + 1, seen = ?2, expires = ?3 WHERE id = ?1 RETURNING *").bind(id, now, expires).first();
}

async function create(env, body, ip, now) {
  const { kind, lat, lon } = body ?? {};
  const course = typeof body?.course === "number" && body.course >= 0 && body.course < 360 ? body.course : null;
  const age = Number.isFinite(body?.age_s) ? Math.min(Math.max(Math.round(body.age_s), 0), MAX_AGE_AT_SEND) : 0;
  if (!Object.hasOwn(LIFE, kind) || !Number.isFinite(lat) || !Number.isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) {
    return json({ error: "report" }, 400);
  }
  // The same thing already reported here counts as a confirmation of it, not as a second report.
  const near = [];
  for (const dy of [-0.002, 0, 0.002]) for (const dx of [-0.002, 0, 0.002]) near.push(tileOf(lat + dy, lon + dx));
  const tiles = [...new Set(near)];
  const marks = tiles.map((_, i) => `?${i + 3}`).join(",");
  const { results } = await env.DB.prepare(`SELECT * FROM reports WHERE kind = ?1 AND expires > ?2 AND tile IN (${marks})`)
    .bind(kind, now, ...tiles).all();
  const same = results.find((r) => !gone(r) && sameWay(r.course, course) && meters(r, { lat, lon }) <= SAME_M);
  if (same) return json({ report: shown(await vote(env, same.id, ip, true, now), now), merged: true });

  const id = crypto.randomUUID(), undo = crypto.randomUUID(), created = now - age;
  const row = await env.DB.prepare(
    "INSERT INTO reports (id, kind, lat, lon, course, tile, created, seen, expires, undo) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7, ?8, ?9) RETURNING *"
  ).bind(id, kind, lat, lon, course, tileOf(lat, lon), created, created + LIFE[kind], undo).first();
  // The reporter has had their say: their own "still there" does not count.
  await env.DB.prepare("INSERT OR IGNORE INTO votes (report, voter) VALUES (?1, ?2)").bind(id, await keyed(env, `voter|${id}|${ip}`)).run();
  return json({ report: shown(row, now), undo }, 201);
}

export async function handle(request, env, now = Math.floor(Date.now() / 1000)) {
  if (!env.SECRET) return json({ error: "not set up" }, 500);
  const url = new URL(request.url);
  const path = url.pathname.split("/").filter(Boolean);  // v1 / reports / <id> / votes
  if (path[0] !== "v1" || path[1] !== "reports") return json({ error: "not found" }, 404);
  if (request.method === "GET" && path.length === 2) return list(env, url, now);

  const ip = request.headers.get("cf-connecting-ip") || "local";
  let body = null;
  if (request.method === "POST") {
    const text = await request.text();
    if (text.length > 500) return json({ error: "too long" }, 413);
    try { body = JSON.parse(text); } catch { return json({ error: "json" }, 400); }
  }
  if (request.method === "POST" && path.length === 2) {
    if (!(await allowed(env, ip, "report", now))) return json({ error: "too many" }, 429);
    await sweep(env, now);
    return create(env, body, ip, now);
  }
  if (request.method === "POST" && path.length === 4 && path[3] === "votes") {
    if (body?.vote !== "yes" && body?.vote !== "no") return json({ error: "vote" }, 400);
    if (!(await allowed(env, ip, "vote", now))) return json({ error: "too many" }, 429);
    const r = await vote(env, path[2], ip, body.vote === "yes", now);
    return r ? json({ report: shown(r, now), gone: gone(r) }) : json({ error: "not found" }, 404);
  }
  if (request.method === "DELETE" && path.length === 3) {
    const undo = url.searchParams.get("undo") || "";
    const r = await env.DB.prepare("DELETE FROM reports WHERE id = ?1 AND undo = ?2 RETURNING id").bind(path[2], undo).first();
    if (!r) return json({ error: "not found" }, 404);
    await env.DB.prepare("DELETE FROM votes WHERE report = ?1").bind(path[2]).run();
    return json({ ok: true });
  }
  return json({ error: "not found" }, 404);
}

export default {
  fetch: (request, env) => handle(request, env).catch(() => json({ error: "server" }, 500)),
};
