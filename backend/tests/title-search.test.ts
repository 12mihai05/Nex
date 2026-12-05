import { createClient } from "@libsql/client";
import { drizzle } from "drizzle-orm/libsql";
import { afterAll, afterEach, beforeAll, expect, it, vi } from "vitest";
import { readFile } from "node:fs/promises";
import * as schema from "../src/db/schema.js";
import { LiveTmdbRepository } from "../src/repositories/tmdb-repository.js";

const client = createClient({ url: ":memory:" });
beforeAll(async () => {
  const migration = await readFile(new URL("../drizzle/0000_perfect_hellfire_club.sql", import.meta.url), "utf8");
  await client.executeMultiple(migration.replaceAll("--> statement-breakpoint", ""));
});
afterAll(() => client.close());
afterEach(() => vi.unstubAllGlobals());

const movie = (id: number, title: string) => ({ id, title, media_type: "movie" });
const catalog = () => new LiveTmdbRepository("synthetic-test-token", drizzle(client, { schema }));
const options = { region: "RO", summaryOnly: true };

it("makes a well-known verified alternate edition visible among namesakes without dropping other results", async () => {
  const first = [
    movie(1, "Line of Fire"), movie(2, "Line of Fire"),
    { id: 1, name: "Line of Fire", media_type: "tv" },
    movie(9386, "In the Line of Fire"),
    ...Array.from({ length: 16 }, (_, index) => movie(20 + index, `In the Line of Fire: Part ${index}`)),
  ];
  const second = [
    ...Array.from({ length: 5 }, (_, index) => movie(50 + index, `A Line of Fire: Part ${index}`)),
    {...movie(395991, "Only the Brave"), vote_count: 1800}, movie(1000, "Other provider match"), first[0],
  ];
  const calls = vi.fn(async (url: URL) => {
    if (url.pathname.endsWith("/search/multi")) {
      if (url.searchParams.get("query") === "Only the Brave") {
        return Response.json({ results: [second[5]], total_pages: 1 });
      }
      const results = url.searchParams.get("page") === "2" ? second : first;
      return Response.json({ results, total_pages: 2 });
    }
    if (url.pathname.endsWith("/movie/395991")) {
      return Response.json({ alternative_titles: { titles: [{ title: "Line of Fire" }] } });
    }
    return Response.json({});
  });
  vi.stubGlobal("fetch", calls);
  const repository = catalog();
  const query = { ...options, query: "Line of Fire" };
  const {items: pageOne, hasMore} = await repository.searchPage(query);
  const {items: pageTwo, hasMore: hasThirdPage} = await repository.searchPage({ ...query, page: 2 });
  expect(hasMore).toBe(true);
  expect(hasThirdPage).toBe(false);
  expect(pageOne.slice(0, 5).map(({ mediaType, id }) => [mediaType, id])).toEqual([
    ["movie", 395991], ["movie", 1], ["movie", 2], ["series", 1], ["movie", 9386],
  ]);
  expect(pageOne[0]?.matchedTitle).toBe("Line of Fire");
  expect(pageOne[1]?.matchedTitle).toBeUndefined();
  expect(pageOne).toHaveLength(20);
  expect(pageTwo).toHaveLength(7);
  expect(new Set([...pageOne, ...pageTwo].map(i => `${i.mediaType}:${i.id}`)).size).toBe(27);
  expect(calls.mock.calls.length).toBeLessThanOrEqual(6);
  const warmCount = calls.mock.calls.length;
  expect(await repository.search(query)).toEqual(pageOne);
  expect(await catalog().search(query)).toEqual(pageOne);
  expect(calls).toHaveBeenCalledTimes(warmCount);
  expect((await repository.search({ ...options, query: "Only the Brave" }))[0]?.id).toBe(395991);
});

it("reports later pages even when the first two contain no titles", async () => {
  vi.stubGlobal("fetch", vi.fn(async () => Response.json({
    results: [{ id: 1, name: "Person Name", media_type: "person" }], total_pages: 3,
  })));
  const repository = catalog();
  const query = { ...options, query: "Person Name" };
  await expect(repository.searchPage(query)).resolves.toEqual({items: [], hasMore: true});
  await expect(repository.searchPage({...query, page: 2})).resolves.toEqual({items: [], hasMore: true});
  await expect(repository.searchPage({...query, page: 3})).resolves.toEqual({items: [], hasMore: false});
});

it.each(["羅馬假日", "罗马", "Vacanta la Roma"])("ranks TMDb translations for %s", async query => {
  vi.stubGlobal("fetch", vi.fn(async (url: URL) => {
    if (url.pathname.endsWith("/search/multi")) {
      return Response.json({ results: [movie(1, `${query} 2`), movie(2, "Roman Holiday")], total_pages: 1 });
    }
    return Response.json({
      translations: { translations: [{ data: { title: "羅馬假日" } }, { data: { title: "罗马" } }, { data: { title: "Vacanța la Roma" } }] },
    });
  }));
  expect((await catalog().search({ ...options, query })).map(i => i.id)).toEqual([2, 1]);
});

it("keeps unique exact and short partial searches to one upstream request", async () => {
  const fetcher = vi.fn(async () => Response.json({
    results: [movie(395991, "Only the Brave"), movie(42, "Opaque provider match")],
    total_pages: 20,
  }));
  vi.stubGlobal("fetch", fetcher);
  const repository = catalog();
  for (const query of ["Only the Brave", "Onl", "Only"]) {
    fetcher.mockClear();
    expect((await repository.search({ ...options, region: "FR", query }))[0]?.id).toBe(395991);
    expect(fetcher).toHaveBeenCalledTimes(1);
  }
});

it("keeps typo recovery when alias metadata is unavailable", async () => {
  const fetcher = vi.fn(async (url: URL) => {
    if (!url.pathname.endsWith("/search/multi")) return new Response(null, {status: 503});
    return Response.json({
      results: url.searchParams.get("query") === "dinosaur" ? [movie(8, "Dinosaur Island")] : [movie(9, "Opaque provider match")],
      total_pages: 1,
    });
  });
  vi.stubGlobal("fetch", fetcher);
  expect((await catalog().search({ ...options, query: "Dinosaur Islad" })).map(i => i.id)).toEqual([8, 9]);
  expect(fetcher).toHaveBeenCalledTimes(4);
});
