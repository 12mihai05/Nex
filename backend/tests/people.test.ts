import {createClient} from "@libsql/client";
import {migrate} from "drizzle-orm/libsql/migrator";
import {fileURLToPath} from "node:url";
import {getDatabase, closeDatabase} from "../src/db/client.js";
import {resetConfigForTests} from "../src/config.js";
import {drizzle} from "drizzle-orm/libsql";
import {afterEach, expect, it, vi} from "vitest";
import * as schema from "../src/db/schema.js";
import {LiveTmdbRepository} from "../src/repositories/tmdb-repository.js";
import {filmographyQuerySchema} from "../src/domain/people.js";

const client = createClient({url: ":memory:"});
const db = drizzle(client, {schema});
afterEach(() => vi.unstubAllGlobals());

it("requires a session and exposes the people and cast routes to a test account", async () => {
  vi.stubEnv("TURSO_DATABASE_URL", ":memory:");
  vi.stubEnv("TURSO_AUTH_TOKEN", "");
  vi.stubEnv("OPENAI_API_KEY", "");
  vi.stubEnv("TMDB_READ_ACCESS_TOKEN", "synthetic-token");
  vi.stubEnv("BETTER_AUTH_URL", "http://localhost:8787");
  vi.stubEnv("NEX_INVITE_CODE", "synthetic-local-invite");
  resetConfigForTests();
  try {
    await migrate(getDatabase(), {migrationsFolder: fileURLToPath(new URL("../drizzle", import.meta.url))});
    const {default: app} = await import("../src/app.js");
    const origin = "http://localhost:8787";
    const person = {id: 42, name: "Playable Actor"};
    vi.stubGlobal("fetch", vi.fn(async (url: URL) => {
      if (url.pathname.endsWith("/search/person")) return Response.json({results: [person]});
      if (url.pathname.endsWith("/person/42")) return Response.json({...person, combined_credits: {cast: []}});
      if (url.pathname.endsWith("/movie/1/credits")) return Response.json({cast: [person]});
      return new Response(null, {status: 404});
    }));
    expect((await app.request(origin + "/api/people/search?q=actor")).status).toBe(401);
    expect((await app.request(origin + "/api/title/movie/1/cast")).status).toBe(401);
    const signed = await app.request(origin + "/api/auth/sign-up/email", {
      method: "POST",
      headers: {"content-type": "application/json", origin, "x-nex-invite": "synthetic-local-invite"},
      body: JSON.stringify({email: "actor-test@example.test", password: "SyntheticTestOnly!Password7", name: "Actor Test"}),
    });
    expect(signed.status).toBe(200);
    const token = signed.headers.get("set-auth-token");
    expect(token).toBeTruthy();
    const get = (path: string) => app.request(origin + path, {headers: {authorization: `Bearer ${token}`}});
    expect(await (await get("/api/people/search?q=actor")).json()).toMatchObject({data: [person]});
    expect(await (await get("/api/people/42/filmography")).json()).toMatchObject({data: {person, credits: [], next: null}});
    expect(await (await get("/api/title/movie/1/cast")).json()).toMatchObject({data: [{...person, order: 0}]});
    expect((await get("/api/people/42/filmography?coStar=42")).status).toBe(400);
    expect((await get("/api/people/42/filmography?coStars=2,42")).status).toBe(400);
    expect((await get("/api/people/42/filmography?coStars=2,nope")).status).toBe(400);
    expect((await get("/api/people/42/filmography?after=invalid")).status).toBe(400);
  } finally {
    await closeDatabase();
    vi.unstubAllEnvs();
    resetConfigForTests();
  }
});

it("returns ordered, ID-based cast data alongside the legacy names", async () => {
  const cast = [
    {id: 22, name: "Same Name", character: "Pilot", order: 2},
    {id: 11, name: "Same Name", character: "Driver (voice)", order: 0, profile_path: "/driver.jpg"},
    {id: 11, name: "Same Name", character: "Narrator", order: 1},
  ];
  vi.stubGlobal("fetch", vi.fn(async (url: URL) => Response.json(
    url.pathname.endsWith("/credits")
      ? {cast}
      : {id: 1, title: "Test", release_date: "2020-12-02", credits: {cast}, "watch/providers": {results: {}}},
  )));
  const catalog = new LiveTmdbRepository("synthetic-token", db);
  const title = await catalog.getTitle("movie", 1, "RO");
  expect(title?.cast).toEqual(["Same Name", "Same Name", "Same Name"]);
  expect(title?.castCredits).toEqual([
    {id: 11, name: "Same Name", character: "Driver (voice) / Narrator", order: 0, profileUrl: "https://image.tmdb.org/t/p/w185/driver.jpg"},
    {id: 22, name: "Same Name", character: "Pilot", order: 2, profileUrl: null},
  ]);
  expect(title?.castCount).toBe(2);
  expect(await catalog.castCredits("movie", 1)).toEqual(title?.castCredits);
});

it("makes billed cast beyond the embedded preview reachable and follows People pages", async () => {
  const cast = Array.from({length: 18}, (_, order) => ({
    id: 120 + order, order, name: `Actor ${order + 1}`,
  }));
  vi.stubGlobal("fetch", vi.fn(async (url: URL) => {
    if (url.pathname.endsWith("/credits")) return Response.json({cast});
    if (url.pathname.endsWith("/search/person")) return Response.json({
      results: [cast[url.searchParams.get("page") === "2" ? 1 : 0]], total_pages: 2,
    });
    return Response.json({id: 1, title: "Test", release_date: "2020-12-02", credits: {cast}, "watch/providers": {results: {}}});
  }));
  const catalog = new LiveTmdbRepository("synthetic-token", db);
  const title = await catalog.getTitle("movie", 1, "RO");
  expect(title?.castCredits).toHaveLength(16);
  expect(title?.castCount).toBe(18);
  expect(await catalog.castCredits("movie", 1)).toHaveLength(18);
  expect(await catalog.searchPeople("Actor", 1)).toMatchObject({people: [{id: 120}], hasMore: true});
  expect(await catalog.searchPeople("Actor", 2)).toMatchObject({people: [{id: 121}], hasMore: false});
});

it("intersects cast identities and filters before paging without per-title requests", async () => {
  const movie = (id: number, genres: number[] = [18]) => ({
    id, media_type: "movie", title: `Film ${id}`, release_date: "2020-01-01",
    genre_ids: genres, character: "Scout",
  });
  const series = {id: 40, media_type: "tv", name: "Series 40", first_air_date: "2022-01-01", genre_ids: [18], character: "Host"};
  const sharedSeries = {...series, id: 50, name: "Shared Series", first_air_date: "2023-01-01", character: "Self"};
  const actor = {
    id: 1, name: "Actor",
    combined_credits: {
      cast: [
        series, sharedSeries, movie(40), ...Array.from({length: 25}, (_, index) => movie(index + 1)),
        {...movie(40), character: "Narrator (voice)"}, movie(41, [35]),
      ],
      crew: [{...movie(500), job: "Director"}],
    },
  };
  const coStar = {
    id: 2, name: "Co-star",
    combined_credits: {cast: [movie(40), movie(41, [35]), sharedSeries], crew: [{...series, job: "Writer"}]},
  };
  const fetcher = vi.fn(async (url: URL) => {
    if (url.pathname.includes("/genre/")) {
      return Response.json({genres: [{id: 18, name: "Drama"}, {id: 35, name: "Comedy"}]});
    }
    if (url.pathname.endsWith("/person/1")) return Response.json(actor);
    if (url.pathname.endsWith("/person/2")) return Response.json(coStar);
    if (url.pathname.endsWith("/person/3")) return Response.json({
      id: 3, name: "Another co-star", combined_credits: {cast: [movie(40), series]},
    });
    return new Response(null, {status: 404});
  });
  vi.stubGlobal("fetch", fetcher);
  const catalog = new LiveTmdbRepository("synthetic-token", db);
  const first = await catalog.filmography(1, {mediaType: "any"});
  expect(first?.credits).toHaveLength(20);
  expect(first?.credits[0]?.item.mediaType).toBe("series");
  expect(first?.next).toBeTruthy();
  const second = await catalog.filmography(1, filmographyQuerySchema.parse({after: first?.next}));
  const credits = [...first!.credits, ...second!.credits];
  expect(credits).toHaveLength(29);
  expect(second?.next).toBeNull();
  expect(credits.filter(credit => credit.item.id === 40)).toHaveLength(2);
  expect(credits.find(credit => credit.item.title === "Film 40")?.characters).toEqual(["Scout", "Narrator (voice)"]);
  expect(credits.every(credit => credit.item.metadataOnly)).toBe(true);
  expect(fetcher).toHaveBeenCalledTimes(3);

  const shared = await catalog.filmography(1, {mediaType: "any", coStar: 2});
  expect(shared?.credits.map(credit => credit.item.id)).toEqual([50, 40, 41]);
  const allCoStars = await catalog.filmography(1, filmographyQuerySchema.parse({
    coStar: "2", coStars: "2,3",
  }));
  expect(allCoStars?.credits.map(credit => credit.item.title)).toEqual(["Film 40"]);
  const characterMatch = await catalog.filmography(1, {mediaType: "any", q: "nàrrator"});
  expect(characterMatch?.credits.map(credit => credit.item.title)).toEqual(["Film 40"]);
  const entireFilmography = await catalog.filmography(1, {mediaType: "movie", q: "film 9"});
  expect(first?.credits.some(credit => credit.item.title === "Film 9")).toBe(false);
  expect(entireFilmography?.credits.map(credit => credit.item.title)).toEqual(["Film 9"]);
  const filtered = await catalog.filmography(1, {mediaType: "movie", coStar: 2, genre: 35});
  expect(filtered?.credits.map(credit => credit.item.id)).toEqual([41]);
  const seriesOnly = await catalog.filmography(1, {mediaType: "series", coStar: 2});
  expect(seriesOnly?.credits).toMatchObject([
    {item: {id: 50, mediaType: "series"}, characters: ["Self"]},
  ]);
  expect(await catalog.filmography(999, {mediaType: "any"})).toBeNull();
  expect((await catalog.knowledge("person", 1)).crew).toMatchObject([{id: 500, job: "Director"}]);
  expect(fetcher.mock.calls.filter(([url]) => url.pathname.endsWith("/person/1"))).toHaveLength(1);
});

it("prioritizes exact names, keeps homonyms distinct, and bounds typo fallback", async () => {
  const match = {id: 2, name: "Johanna Smith", known_for_department: "Acting",
    known_for: [{title: "A film"}, {name: "A series"}]};
  const fetcher = vi.fn(async (url: URL) => Response.json({
    results: url.searchParams.get("query") === "Johanna Smith"
      ? [{id: 1, name: "Johanna Smith Jr"}, match, {...match, id: 3}, match]
      : url.searchParams.get("query") === "smith"
      ? [match, {id: 5, name: "Out of scope"}]
      : url.searchParams.get("query") === "李小龍" ? [{id: 10, name: "李小龍"}] : [],
  }));
  vi.stubGlobal("fetch", fetcher);
  const catalog = new LiveTmdbRepository("synthetic-token", db);
  expect((await catalog.searchPeople("Johanna Smith")).people.map(person => person.id)).toEqual([2, 3, 1]);
  expect((await catalog.searchPeople("Johana Smith")).people).toMatchObject([{id: 2, knownFor: ["A film", "A series"]}]);
  expect((await catalog.searchPeople("李小龍")).people[0]?.id).toBe(10);
  expect(fetcher).toHaveBeenCalledTimes(5);
  expect((await catalog.searchPeople("Nobodyhere")).people).toEqual([]);
  expect(fetcher).toHaveBeenCalledTimes(7);
});
