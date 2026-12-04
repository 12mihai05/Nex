import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { expect, it } from "vitest";

const cwd = fileURLToPath(new URL("../", import.meta.url));
function run(script: string, url: string, vercel = "") {
  return spawnSync(process.execPath, ["--import", "tsx", "--input-type=module", "-e", script], {
    cwd,
    encoding: "utf8",
    timeout: 20_000,
    env: { ...process.env, VITEST: "true", NODE_ENV: "test", VERCEL: vercel,
      TURSO_DATABASE_URL: url, TURSO_AUTH_TOKEN: "", OPENAI_API_KEY: "", TMDB_READ_ACCESS_TOKEN: "",
      BETTER_AUTH_URL: "http://localhost:8787", BETTER_AUTH_SECRET: "runtime-test-secret-with-at-least-32-characters",
      NEX_INVITE_CODE: "test-invite", EPG_SYNC_SECRET: "test-sync-secret", EPG_SOURCE_TYPE: "fixture" },
  });
}

it("serves health on remote Turso without loading native SQLite", () => {
  const result = run(`
    import Module from "node:module";
    const originalLoad = Module._load;
    Module._load = function(id, ...args) {
      if (id === "libsql" || id.startsWith("@libsql/linux") || id === "@libsql/client")
        throw new Error("NATIVE_SQLITE_LOADED");
      return originalLoad.call(this, id, ...args);
    };
    const { default: app } = await import("./src/app.ts");
    const response = await app.request("http://localhost/api/health");
    const body = await response.json();
    if (response.status !== 200 || body.status !== "ok" || body.integrations.database !== "turso")
      throw new Error("HEALTH_CHECK_FAILED");
    await (await import("./src/db/client.ts")).closeDatabase();
  `, "libsql://runtime-test.invalid", "1");
  expect(result.stderr).not.toContain("NATIVE_SQLITE_LOADED");
  expect(result.status).toBe(0);
}, 30_000);

it("still supports local in-memory SQLite", () => {
  const result = run(`
    const { getDatabase, closeDatabase } = await import("./src/db/client.ts");
    const { sql } = await import("drizzle-orm");
    await getDatabase().run(sql.raw("SELECT 1"));
    await closeDatabase();
  `, ":memory:");
  expect(result.status).toBe(0);
}, 30_000);

it("shows an authenticated movie alert until the inbox event is delivered", () => {
  const result = run(`
    import assert from "node:assert/strict";
    const { getDatabase, closeDatabase } = await import("./src/db/client.ts");
    const { migrate } = await import("drizzle-orm/libsql/migrator");
    const { FixtureTmdbRepository } = await import("./src/repositories/tmdb-repository.ts");
    const { ReleaseTracking } = await import("./src/services/release-tracking.ts");
    const db = getDatabase();
    await migrate(db, { migrationsFolder: "./drizzle" });
    const date = new Date(Date.now() + 2 * 86400000).toISOString().slice(0, 10);
    const catalogReleases = async (mediaType, id, country) => ({
      title: "Test film", releases: [{ key: "cinema:" + country, kind: "cinema", date, season: null, country }]
    });
    Object.assign(FixtureTmdbRepository.prototype, { releases: catalogReleases });
    const { default: app } = await import("./src/app.ts");
    const { auth } = await import("./src/auth.ts");
    const signup = await auth.handler(new Request("http://localhost:8787/api/auth/sign-up/email", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ name: "Test", email: "release-alert@example.test", password: "release-test-password-12345" })
    }));
    assert.equal(signup.status, 200);
    const token = signup.headers.get("set-auth-token");
    assert.ok(token);
    const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json" };
    const request = (path, body) => app.request("http://localhost:8787" + path, {
      headers, ...(body ? { method: "POST", body: JSON.stringify(body) } : {})
    });
    const alert = async () => {
      const response = await request("/api/title/movie/42/releases");
      assert.equal(response.status, 200);
      return (await response.json()).data.alerts.find(row => row.kind === "cinema");
    };
    const follow = () => request("/api/me/release-subscriptions", {
      mediaType: "movie", tmdbId: 42, kind: "cinema", enabled: true
    });
    assert.deepEqual(await alert(), { kind: "cinema", enabled: false, actionable: true, allowUnknown: false });
    assert.equal((await follow()).status, 200);
    assert.equal((await alert()).enabled, true);
    const tracking = new ReleaseTracking(new FixtureTmdbRepository(), db);
    assert.equal((await tracking.sync(new Date(date + "T12:00:00Z"))).created, 1);
    assert.deepEqual(await alert(), { kind: "cinema", enabled: false, actionable: false, allowUnknown: false });
    assert.equal((await follow()).status, 409);
    const inbox = await request("/api/me/notifications");
    assert.equal(inbox.status, 200);
    const items = (await inbox.json()).data.items;
    assert.equal(items.length, 1);
    const formattedDate = new Intl.DateTimeFormat("en-GB", { day:"numeric",month:"long",year:"numeric",timeZone:"UTC" }).format(new Date(date + "T00:00:00Z"));
    assert.equal(items[0].body, "In cinemas in Romania from " + formattedDate + ".");
    assert.equal(items[0].release.date, date);
    await closeDatabase();
  `, ":memory:");
  expect(result.status, "Authenticated release alert subprocess failed").toBe(0);
}, 30_000);

it("rejects local database configuration on Vercel before loading SQLite", () => {
  const result = run(`
    const { getDatabase } = await import("./src/db/client.ts");
    try { getDatabase(); process.exitCode = 1; }
    catch (error) { if (error.message !== "REMOTE_DATABASE_REQUIRED") process.exitCode = 1; }
  `, "file:./local.db", "1");
  expect(result.status).toBe(0);
}, 30_000);

it("omits genre-only explanations from compact Home and Pick while preserving a named cast match", () => {
  const result = run(`
    import assert from "node:assert/strict";
    const { getDatabase, closeDatabase } = await import("./src/db/client.ts");
    const { migrate } = await import("drizzle-orm/libsql/migrator");
    await migrate(getDatabase(), { migrationsFolder: "./drizzle" });
    const { auth } = await import("./src/auth.ts");
    const { default: app } = await import("./src/app.ts");
    const origin = "http://localhost:8787";
    const signup = await auth.handler(new Request(origin + "/api/auth/sign-up/email", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ name: "Taste test", email: "specific-taste@example.test", password: "taste-test-password-12345" })
    }));
    assert.equal(signup.status, 200);
    const token = signup.headers.get("set-auth-token");
    assert.ok(token);
    const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json" };
    const call = async (path, method, body) => {
      const response = await app.request(origin + path, {
        headers, method, ...(body ? { body: JSON.stringify(body) } : {})
      });
      const json = await response.json();
      assert.equal(response.status, 200, JSON.stringify(json));
      return json.data;
    };
    const saveSignal = (dimension, key) => call("/api/me/taste", "PUT", {
      signals: [{ dimension, key, score: 1, confidence: 1, evidenceCount: 1, source: "explicit_edit" }]
    });
    const home = async () => (await call("/api/discovery?compact=true&batch=0&plan=" +
      encodeURIComponent(JSON.stringify(["for-you"])), "GET")).flatMap(row => row.items);
    const pick = () => call("/api/surprise", "POST", { mediaType: "series", excludedIds: [87108] });
    await saveSignal("genre", "Drama");
    const generic = await home();
    assert.ok(generic.length > 1);
    assert.ok(generic.every(row => !Object.hasOwn(row, "explanation")));
    const genrePick = await pick();
    assert.equal(genrePick.item.id, 1396);
    assert.match(genrePick.reason, /drama fits your taste/i);
    assert.ok(!Object.hasOwn(genrePick, "explanation"));
    await saveSignal("actor", "Bryan Cranston");
    const informed = await home();
    const first = informed.find(row => row.item.id === 1396);
    assert.match(first.explanation, /features Bryan Cranston/);
    const other = informed.find(row => row.item.id === 87108);
    assert.ok(other && !Object.hasOwn(other, "explanation"));
    const informedPick = await pick();
    assert.equal(informedPick.item.id, 1396);
    assert.equal(informedPick.explanation, first.explanation);
    await closeDatabase();
  `, ":memory:");
  expect(result.status, result.stderr).toBe(0);
}, 30_000);

it("renews a signed device session and invalidates it on logout", () => {
  const result = run(`
    import assert from "node:assert/strict";
    const { getDatabase, closeDatabase } = await import("./src/db/client.ts");
    const { migrate } = await import("drizzle-orm/libsql/migrator");
    const { session } = await import("./src/db/schema.ts");
    const db = getDatabase();
    await migrate(db, { migrationsFolder: "./drizzle" });
    const { auth } = await import("./src/auth.ts");
    const { default: app } = await import("./src/app.ts");
    assert.equal((await app.request("http://localhost:8787/api/discovery")).status, 401);
    assert.equal((await app.request("http://localhost:8787/api/chat", {method:"DELETE"})).status, 401);
    assert.equal((await app.request("http://localhost:8787/api/title/movie/27205/extras")).status, 401);
    assert.equal((await app.request("http://localhost:8787/api/title/series/1396/seasons/1")).status, 401);
    assert.equal((await app.request("http://localhost:8787/api/title/movie/329865/broadcasts")).status, 401);
    assert.equal((await app.request("http://localhost:8787/api/catalog?mediaType=movie")).status, 401);
    assert.equal((await app.request("http://localhost:8787/api/providers?country=FR")).status, 401);
    const request = (path, method = "GET", headers = {}, body) => auth.handler(new Request(
      "http://localhost:8787/api/auth/" + path,
      { method, headers: { "Content-Type": "application/json", ...headers }, ...(body ? { body: JSON.stringify(body) } : {}) }
    ));
    const signup = await request("sign-up/email", "POST", {}, {
      name: "Session test", email: "session@example.test", password: "test-only-password-12345"
    });
    assert.equal(signup.status, 200);
    const token = signup.headers.get("set-auth-token");
    assert.ok(token);
    const headers = { Authorization: "Bearer " + token };
    const guide = await app.request("http://localhost:8787/api/tv/guide", {headers});
    assert.equal(guide.status, 200);
    const {data:guideData} = await guide.json();
    assert.ok(Math.abs(Date.now() - Date.parse(guideData.serverNow)) < 30_000);
    assert.ok(Date.parse(guideData.serverNow) - Date.parse(guideData.start) < 30*60_000);
    assert.equal(guideData.coverageEnd, null);
    const addToLibrary = await app.request("http://localhost:8787/api/me/watchlist", {
      method: "POST",
      headers: { ...headers, "Content-Type": "application/json" },
      body: JSON.stringify({ mediaType: "movie", tmdbId: 329865, title:"Arrival" })
    });
    assert.equal(addToLibrary.status, 201);
    const library = await app.request("http://localhost:8787/api/me/library?shelf=watchlist&q=Arrival", {headers});
    assert.equal(library.status, 200);
    const {data:libraryData} = await library.json();
    assert.deepEqual(libraryData.items.map(item => item.id), [329865]);
    assert.equal(libraryData.total, 1);
    assert.equal(libraryData.hasMore, false);
    assert.equal((await app.request("http://localhost:8787/api/me/watchlist/movie/329865", {method:"DELETE",headers})).status, 204);
    assert.equal((await app.request("http://localhost:8787/api/discovery?batch=0", {headers})).status, 200);
    assert.equal((await app.request("http://localhost:8787/api/discovery?batch=6", {headers})).status, 400);
    assert.equal((await app.request("http://localhost:8787/api/discovery?watchStatus=unknown", {headers})).status, 400);
    assert.equal((await app.request("http://localhost:8787/api/discovery?providerIds=", {headers})).status, 400);
    const rewatch = await app.request("http://localhost:8787/api/discovery?batch=0&watchStatus=again", {headers});
    assert.equal(rewatch.status, 200);
    assert.deepEqual((await rewatch.json()).data, []);
    const unowned = await app.request("http://localhost:8787/api/discovery?providerIds=999999", {headers});
    assert.equal(unowned.status, 200);
    assert.deepEqual((await unowned.json()).data, []);
    assert.equal((await app.request("http://localhost:8787/api/discovery?batch=1&plan=invalid", {headers})).status, 400);
    assert.equal((await app.request("http://localhost:8787/api/title/series/1396/seasons/-1", {headers})).status, 400);
    assert.equal((await app.request("http://localhost:8787/api/title/movie/27205/extras", {headers})).status, 200);
    assert.equal((await app.request("http://localhost:8787/api/discovery?batch=1&mediaType=movie&minMinutes=90&maxMinutes=60", {headers})).status, 400);
    assert.equal((await app.request("http://localhost:8787/api/catalog?mediaType=series&minMinutes=20", {headers})).status, 400);
    const catalog = await app.request("http://localhost:8787/api/catalog?mediaType=movie&minMinutes=70&maxMinutes=90", {headers});
    assert.equal(catalog.status, 200);
    assert.equal(catalog.headers.get("cache-control"), "private, no-store");
    assert.ok((await catalog.json()).data.every(i => i.mediaType === "movie" && i.runtimeMinutes >= 70 && i.runtimeMinutes <= 90));
    const settings = await app.request("http://localhost:8787/api/me/settings", { headers });
    const favoritesSearch = await app.request("http://localhost:8787/api/search?q=Arrival&mode=onboarding", {headers});
    assert.equal(favoritesSearch.status, 200);
    assert.ok((await favoritesSearch.json()).data.every(i => i.metadataOnly === true));
    assert.equal((await settings.json()).data.user.name, "Session test");
    const initial = (await db.select().from(session))[0];
    assert.ok(initial.expiresAt.getTime() - Date.now() > 364 * 86400000);
    // Simulate an active device coming back after the refresh interval.
    await db.update(session).set({
      expiresAt: new Date(Date.now() + 360 * 86400000),
      updatedAt: new Date(Date.now() - 5 * 86400000)
    });
    const restored = await request("get-session", "GET", headers);
    assert.ok((await restored.json()).user);
    const renewed = (await db.select().from(session))[0];
    assert.ok(renewed.expiresAt.getTime() - Date.now() > 364 * 86400000);
    const logout = await request("sign-out", "POST", headers, {});
    assert.equal(logout.status, 200);
    assert.equal(await (await request("get-session", "GET", headers)).json(), null);
    const login = await request("sign-in/email", "POST", {}, { email: "session@example.test", password: "test-only-password-12345" });
    assert.equal(login.status, 200);
    const deletionHeaders = { Authorization: "Bearer " + login.headers.get("set-auth-token") };
    await db.update(session).set({ createdAt: new Date(Date.now() - 2 * 86400000) });
    assert.equal((await request("delete-user", "POST", deletionHeaders, {})).status, 400);
    assert.equal((await request("delete-user", "POST", deletionHeaders, { password: "incorrect-test-password" })).status, 400);
    assert.ok((await (await request("get-session", "GET", deletionHeaders)).json()).user);
    assert.equal((await request("delete-user", "POST", deletionHeaders, { password: "test-only-password-12345" })).status, 200);
    assert.equal(await (await request("get-session", "GET", deletionHeaders)).json(), null);
    await closeDatabase();
  `, ":memory:");
  // Never dump auth responses or tokens on failure.
  expect(result.status, "Device session renewal/revocation subprocess failed").toBe(0);
}, 30_000);
