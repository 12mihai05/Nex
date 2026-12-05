import { and, eq, gt, like, desc, inArray, sql } from "drizzle-orm";
import { z } from "zod";
import {normalizeSearch,rankSearch,searchRelevance,titleRelevance} from '../services/search-ranking.js';
import {providerEditions} from '../services/provider-editions.js';
import {titleKey} from '../services/recommendation.js';
import { getConfig } from "../config.js";
import { contentItemSchema, type ContentItem, type MediaType } from "../domain/types.js";
import { castCreditSchema, filmographyCoStars, type FilmographyPage, type FilmographyQuery, type PeopleSearchPage, type Person } from "../domain/people.js";
import { fixtureCatalog, fixtureProviders } from "../fixtures/catalog.js";
import { getDatabase, type NexDatabase } from "../db/client.js";
import { tmdbCache } from "../db/schema.js";
import {conceptTerms} from "../services/concepts.js";
import {matchesGenre} from '../services/content-traits.js';
import {createHash} from "node:crypto";
import {lt} from "drizzle-orm";
import { normalizeVideos, seasonSummarySchema, episodeSchema, type TitleExtras, type SeasonExtras } from "../domain/title-extras.js";
import { releaseDate, movieReleases, nextCinemaDate, seriesReleases, type ReleaseInfo } from '../domain/releases.js';
import {cinemaDateKind} from '../domain/cinema.js';
import {CinemaRepository,supplementReleases} from './cinema-repository.js';

export interface CatalogSearchOptions {
  query: string;
  region: string;
  page?: number;
  summaryOnly?: boolean;
}

export interface DiscoverOptions {
  region: string;
  providerIds?: number[];
  mediaType?: MediaType | "any";
  maxRuntimeMinutes?: number | null;
  minRuntimeMinutes?: number | null;
  genres?: string[];
  genreMatch?: "any"|"all";
  keywords?: string[];
  originalLanguages?: string[];
  originCountries?: string[];
  page?: number;
  sortBy?: "vote_average.desc" | "popularity.desc";
  limit?: number;
  minYear?: number;
  maxYear?: number;
  minRating?: number;
  minVoteCount?: number;
}

export interface TmdbRepository {
  releases?(mediaType:MediaType,id:number,country:string):Promise<ReleaseInfo>;
  upcoming?(country:string,day:string,page:number):Promise<{items:ContentItem[];hasMore:boolean}>;
  knowledge?(type:'movie'|'series'|'person',id:number):Promise<Record<string,unknown>>;
  episodeKnowledge?(seriesId:number,season:number,episode:number):Promise<Record<string,unknown>>;
  people?(query:string):Promise<Array<{id:number;name:string}>>;
  searchPeople?(query: string, page: number): Promise<PeopleSearchPage>;
  filmography?(id: number, query: FilmographyQuery): Promise<FilmographyPage | null>;
  castCredits?(mediaType: MediaType, id: number): Promise<NonNullable<ContentItem["castCredits"]>>;
  extras?(mediaType: MediaType,id:number):Promise<TitleExtras>;
  season?(id:number,number:number):Promise<SeasonExtras>;
  titleAliases?(mediaType: MediaType, id: number): Promise<string[]>;
  readonly mode: "live" | "fixture";
  search(options: CatalogSearchOptions): Promise<ContentItem[]>;
  searchPage?(options: CatalogSearchOptions): Promise<{items: ContentItem[]; hasMore: boolean}>;
  discover(options: DiscoverOptions): Promise<ContentItem[]>;
  getTitle(mediaType: MediaType, id: number, region: string, ownedProviderIds?: number[]): Promise<ContentItem | null>;
  getProviders(region: string): Promise<Array<{ id: number; name: string; logoUrl: string | null }>>;
  related?(mediaType: MediaType, id: number, region: string,limit?:number,page?:number): Promise<ContentItem[]>;
}

export class FixtureTmdbRepository implements TmdbRepository {
  readonly mode = "fixture" as const;

  async search({ query }: CatalogSearchOptions): Promise<ContentItem[]> {
    const normalized = query.trim().toLocaleLowerCase();
    if (!normalized) return fixtureCatalog;
    return fixtureCatalog.filter((item) =>
      [item.title, item.originalTitle ?? "", ...item.genres, ...item.cast]
        .some((value) => value.toLocaleLowerCase().includes(normalized)),
    );
  }

  async discover(options: DiscoverOptions): Promise<ContentItem[]> {
    return fixtureCatalog.filter((item) => {
      if(options.minYear&&(item.year??0)<options.minYear)return false;
      if(options.maxYear&&(item.year??9999)>options.maxYear)return false;
      if(options.minRating&&(item.rating??0)<options.minRating)return false;
      if(options.minVoteCount&&(item.voteCount??0)<options.minVoteCount)return false;
      if (options.mediaType && options.mediaType !== "any" && item.mediaType !== options.mediaType) return false;
      if(options.originalLanguages?.length&&!options.originalLanguages.includes(item.originalLanguage??""))return false;
      if(options.originCountries?.length&&!item.countries?.some(c=>options.originCountries!.includes(c)))return false;
      if (options.maxRuntimeMinutes && item.runtimeMinutes && item.runtimeMinutes > options.maxRuntimeMinutes) return false;
      if (options.minRuntimeMinutes && (!item.runtimeMinutes || item.runtimeMinutes < options.minRuntimeMinutes)) return false;
      if (options.providerIds?.length && !item.availability.some((entry) => options.providerIds?.includes(entry.providerId))) return false;
      if (options.genres?.length && !(options.genreMatch==='all'?options.genres.every((genre)=>item.genres.some(g=>matchesGenre(genre,g))):options.genres.some((genre) => item.genres.some(g=>matchesGenre(genre,g))))) return false;
      return true;
    });
  }

  async getTitle(mediaType: MediaType, id: number, _region: string, ownedProviderIds: number[] = []): Promise<ContentItem | null> {
    const item = fixtureCatalog.find((candidate) => candidate.id === id && candidate.mediaType === mediaType);
    if (!item) return null;
    return { ...item, availability: item.availability.map((entry) => ({ ...entry, owned: ownedProviderIds.includes(entry.providerId) })) };
  }

  async getProviders(): Promise<typeof fixtureProviders> {
    return fixtureProviders;
  }
}

const tmdbResultSchema = contentItemSchema.partial().passthrough();
const watchOfferSchema = z.object({
  provider_id: z.number().int().positive(),
  provider_name: z.string().trim().min(1),
  logo_path: z.string().nullish(),
});
const watchRegionSchema = z.object({
  link: z.string().optional(),
  flatrate: z.array(watchOfferSchema).optional(),
  free: z.array(watchOfferSchema).optional(),
  ads: z.array(watchOfferSchema).optional(),
  rent: z.array(watchOfferSchema).optional(),
  buy: z.array(watchOfferSchema).optional(),
});
const regionalAvailabilitySchema = contentItemSchema.pick({availability:true,availabilityLink:true});
type RegionalAvailability = z.infer<typeof regionalAvailabilitySchema>;

const offerTypes = [
  ["flatrate", "included"], ["free", "free"], ["ads", "ads"], ["rent", "rent"], ["buy", "buy"],
] as const;
const unavailable: Pick<ContentItem, "availability" | "availabilityStatus"> = {
  availability: [],
  availabilityStatus: "unavailable",
};

export class LiveTmdbRepository implements TmdbRepository {
  async releases(mediaType:MediaType,id:number,country:string):Promise<ReleaseInfo> {
    // Fresh bounded lookup for scheduled checks, independent of the week-long metadata cache.
    const cinemaPromise=mediaType==='movie'&&country==='RO'&&getConfig().CINEMA_IMPORT_ENABLED==='true'
      ?new CinemaRepository(this.db).info(id).catch(()=>undefined):Promise.resolve(undefined);
    const [data,cinema]=await Promise.all([
      this.fetchRequest<Record<string,unknown>>(`/${mediaType==='series'?'tv':'movie'}/${id}`,mediaType==='movie'?{append_to_response:'release_dates',language:'en-US'}:{language:'en-US'}),cinemaPromise,
    ]);
    const info:ReleaseInfo={title:String(data.title??data.name??'Untitled'),releases:mediaType==='movie'?movieReleases(data.release_dates,country):seriesReleases(data)};
    return cinema?supplementReleases(info,cinema):info;
  }
  async upcoming(country:string,day:string,page:number) {
    let supplement:ContentItem[]=[];
    if(country==='RO'&&getConfig().CINEMA_IMPORT_ENABLED==='true'){
      // Freeze supplemental membership for this calendar/day browse. Stable
      // prefix pages prevent skipped IDs when an importer publishes mid-browse.
      const key=`cinema-upcoming:v2:${country}:${day}`;
      const cached=await this.readCache(key);
      if(Array.isArray(cached))supplement=cached.map(i=>contentItemSchema.parse(i));
      else{
        try{
          supplement=await new CinemaRepository(this.db).upcoming(day);
          await this.writeCache(key,'cinema_upcoming',supplement,86400);
        }catch{
          // A transient database failure must not freeze an empty cinema list
          // for the rest of the day. The next request can retry the supplement.
          supplement=[];
        }
      }
    }
    const prefixPages=Math.ceil(supplement.length/20);
    if(page<=prefixPages)return {items:supplement.slice((page-1)*20,page*20).map(i=>({...i,metadataOnly:true})),hasMore:true};
    const upstreamPage=page-prefixPages;
    const payload=await this.request<{results:Record<string,unknown>[];total_pages:number}>('/discover/movie',{
      region:country,with_release_type:'3|2','release_date.gte':day,sort_by:'primary_release_date.asc',
      include_adult:'false',language:'en-US',page:String(upstreamPage),
    });
    const items=await Promise.all(payload.results.map(async raw=>{
      const item=await this.summaryToItem({...raw,media_type:'movie'},country,true);
      const dates=await this.request(`/movie/${item.id}/release_dates`,{});
      const localDate=nextCinemaDate(dates,country,day);
      return {...item,releaseDate:localDate,releaseCountry:country,cinemaDateKind:cinemaDateKind(item.releaseDate??null,localDate),metadataOnly:true};
    }));
    const supplementalIds=new Set(supplement.map(i=>i.id));
    return {items:items.filter(i=>i.releaseDate&&i.releaseDate>day&&!supplementalIds.has(i.id)).sort((a,b)=>a.releaseDate!.localeCompare(b.releaseDate!)||a.id-b.id),hasMore:upstreamPage<Math.min(payload.total_pages,500)};
  }
  async episodeKnowledge(seriesId:number,season:number,episode:number):Promise<Record<string,unknown>> {
    const data=await this.request<Record<string,unknown>>(`/tv/${seriesId}/season/${season}/episode/${episode}`,{language:'en-US',append_to_response:'credits'});
    const credits=data.credits as {cast?:Array<Record<string,unknown>>;crew?:Array<Record<string,unknown>>}|undefined;
    return {id:data.id,name:data.name,overview:data.overview,air_date:data.air_date,runtime:data.runtime,
      season_number:data.season_number,episode_number:data.episode_number,
      cast:credits?.cast?.slice(0,30).map(p=>({id:p.id,name:p.name,character:p.character})),
      crew:credits?.crew?.filter(p=>['Director','Writer','Screenplay'].includes(String(p.job))).slice(0,20).map(p=>({id:p.id,name:p.name,job:p.job}))};
  }
  async people(query:string):Promise<Array<{id:number;name:string}>> {
    const data=await this.request<{results:Array<{id:number;name:string}>}>('/search/person',{query,include_adult:'false'});
    return data.results.slice(0,5).map(p=>({id:p.id,name:p.name}));
  }
  async knowledge(type:'movie'|'series'|'person',id:number):Promise<Record<string,unknown>> {
    const root=type==='series'?'tv':type;
    const data=type==='person' ? await this.personDetails(id) : await this.request<Record<string,unknown>>(`/${root}/${id}`,{language:'en-US',append_to_response:'credits'});
    // Only public, relevant catalog facts. Do not forward the entire API payload.
    const fields=['id','name','title','overview','biography','birthday','deathday','place_of_birth','status','in_production','number_of_seasons','number_of_episodes','first_air_date','last_air_date','next_episode_to_air','last_episode_to_air','production_countries','created_by'];
    const result:Record<string,unknown>=Object.fromEntries(fields.filter(k=>data[k]!==undefined).map(k=>[k,data[k]]));
    const credits=(data.credits??data.combined_credits??{}) as {cast?:Array<Record<string,unknown>>;crew?:Array<Record<string,unknown>>};
    result.cast=(credits.cast??[]).slice(0,30).map(p=>({id:p.id,name:p.name,title:p.title??p.name,character:p.character,mediaType:p.media_type}));
    result.crew=(credits.crew??[]).filter(p=>['Director','Writer','Creator','Screenplay'].includes(String(p.job))).slice(0,20).map(p=>({id:p.id,name:p.name,title:p.title,job:p.job,mediaType:p.media_type}));
    return result;
  }
  private personDetails(id: number) {
    // Share the public metadata cache with Chat; filmography consumes all cast credits.
    return this.request<Record<string, unknown>>(`/person/${id}`, {
      language: "en-US", append_to_response: "combined_credits",
    });
  }

  private person(raw: Record<string, unknown>): Person {
    const knownFor = Array.isArray(raw.known_for) ? raw.known_for.flatMap(title => {
      const name = title?.title ?? title?.name;
      return title?.adult !== true && typeof name === "string" && name.trim() ? [name] : [];
    }) : [];
    return {
      id: Number(raw.id),
      name: String(raw.name),
      profileUrl: this.image(raw.profile_path, "w185"),
      knownFor: [...new Set(knownFor)].slice(0, 3),
      department: typeof raw.known_for_department === "string" ? raw.known_for_department : null,
    };
  }

  async searchPeople(query: string, page = 1): Promise<PeopleSearchPage> {
    const search = async (term: string, page = 1) => {
      const payload = await this.request<{results?: Record<string, unknown>[]; total_pages?: number}>("/search/person", {
        query: term, include_adult: "false", ...(page > 1 ? {page: String(page)} : {}),
      });
      return {
        hasMore: page < Math.min(payload.total_pages ?? 1, 500),
        results: (payload.results ?? []).filter(raw =>
          raw.adult !== true && Number.isSafeInteger(raw.id) && Number(raw.id) > 0 &&
            typeof raw.name === "string" && raw.name.trim()),
      };
    };
    const exact = await search(query, page);
    let {results} = exact;
    if (page === 1 && !results.length && !exact.hasMore) {
      const normalized = normalizeSearch(query);
      const words = normalized.split(" ").sort((a, b) => b.length - a.length);
      const fallback = normalized !== query.toLowerCase()
        ? [normalized]
        : words.length > 1 ? words.filter(word => word.length >= 4).slice(0, 2)
        : normalized.length >= 6 ? [normalized.slice(0, -2)] : [];
      const alternatives = await Promise.all([...new Set(fallback)].filter(Boolean).map(term => search(term)));
      results = alternatives.flatMap(page => page.results).filter(raw => titleRelevance(query, String(raw.name)) >= .68);
    }
    const unique = new Map<number, Person>();
    for (const raw of results) {
      const person = this.person(raw);
      if (!unique.has(person.id)) unique.set(person.id, person);
    }
    return {
      people: [...unique.values()]
        .map(person => ({person, score: titleRelevance(query, person.name)}))
        .sort((a, b) => b.score - a.score)
        .map(({person}) => person),
      hasMore: exact.hasMore,
    };
  }

  async castCredits(mediaType: MediaType, id: number): Promise<NonNullable<ContentItem["castCredits"]>> {
    const credits = await this.request<{cast?: unknown}>(`/${mediaType === "series" ? "tv" : "movie"}/${id}/credits`, {language: "en-US"});
    return this.normalizeCast(credits.cast) ?? [];
  }

  private normalizeCast(raw: unknown): ContentItem["castCredits"] {
    if (!Array.isArray(raw)) return undefined;
    const cast = raw.flatMap((actor, index) => {
      const parsed = castCreditSchema.safeParse({
        id: actor?.id,
        name: typeof actor?.name === "string" ? actor.name.trim() : null,
        order: actor?.order ?? index,
        character: typeof actor?.character === "string" ? actor.character.trim() || null : null,
        profileUrl: this.image(actor?.profile_path, "w185"),
      });
      return parsed.success ? [parsed.data] : [];
    }).sort((a, b) => a.order - b.order);
    const unique = new Map<number, {credit: typeof cast[number]; characters: Set<string>}>();
    for (const actor of cast) {
      const entry = unique.get(actor.id) ?? {credit: actor, characters: new Set<string>()};
      if (actor.character) entry.characters.add(actor.character);
      unique.set(actor.id, entry);
    }
    return [...unique.values()].map(({credit, characters}) => ({
      ...credit, character: [...characters].join(" / ") || null,
    }));
  }

  private castTitles(data: Record<string, unknown>) {
    const raw = (data.combined_credits as {cast?: unknown} | undefined)?.cast;
    const titles = new Map<string, {
      value: Record<string, unknown>; mediaType: MediaType; date: string; characters: Set<string>;
    }>();
    if (!Array.isArray(raw)) return titles;
    for (const credit of raw) {
      if (credit?.adult === true || !Number.isSafeInteger(credit?.id) || credit.id <= 0 ||
          (credit.media_type !== "movie" && credit.media_type !== "tv")) continue;
      const mediaType: MediaType = credit.media_type === "tv" ? "series" : "movie";
      const title = credit.title ?? credit.name;
      if (typeof title !== "string" || !title.trim()) continue;
      const key = `${mediaType}:${credit.id}`;
      const entry = titles.get(key) ?? {
        value: credit,
        mediaType,
        date: releaseDate(credit.release_date ?? credit.first_air_date) ?? "",
        characters: new Set<string>(),
      };
      if (typeof credit.character === "string" && credit.character.trim()) entry.characters.add(credit.character.trim());
      titles.set(key, entry);
    }
    return titles;
  }

  async filmography(id: number, query: FilmographyQuery): Promise<FilmographyPage | null> {
    const getPerson = (id: number) => this.personDetails(id).catch(error => {
      if (error instanceof TmdbError && error.status === 404) return null;
      throw error;
    });
    const actor = await getPerson(id);
    if (!actor || typeof actor.name !== "string") return null;
    let coStar: Person | null = null;
    const titles = this.castTitles(actor);
    for (const id of filmographyCoStars(query)) {
      // Another intersection cannot add a title back. Avoid looking up the
      // remaining credits once the result is known to be empty.
      if (coStar && titles.size === 0) break;
      const person = await getPerson(id);
      if (!person || typeof person.name !== "string") return null;
      coStar ??= this.person(person);
      const shared = this.castTitles(person);
      for (const key of titles.keys()) {
        if (!shared.has(key)) titles.delete(key);
      }
    }
    const candidates = [...titles].flatMap(([key, title]) => {
      if (query.mediaType !== "any" && query.mediaType !== title.mediaType) return [];
      const genres = Array.isArray(title.value.genre_ids)
        ? title.value.genre_ids.filter((id: unknown): id is number => typeof id === "number" && Number.isSafeInteger(id))
        : [];
      return [{...title, key, genres}];
    });
    const genreIds = new Set(candidates.flatMap(title => title.genres));
    const genres = new Map<number, string>();
    if (genreIds.size) {
      const lists = await Promise.all([...new Set(candidates.map(title => title.mediaType))].map(type =>
        this.request<{genres?: Array<{id: number; name: string}>}>(`/genre/${type === "series" ? "tv" : "movie"}/list`, {language:"en-US"})
          .catch(() => null)));
      for (const list of lists) {
        for (const genre of list?.genres ?? []) {
          if (genreIds.has(genre.id)) genres.set(genre.id, genre.name);
        }
      }
    }
    const compare = (a: {date: string; key: string}, b: {date: string; key: string}) =>
      b.date.localeCompare(a.date) || a.key.localeCompare(b.key);
    const [date, key] = query.after?.split("/") ?? [];
    const search = normalizeSearch(query.q ?? "");
    const matching = candidates
      .filter(title => (query.genre === undefined || title.genres.includes(query.genre)) &&
        (!search || [
          title.value.title ?? title.value.name,
          title.value.original_title ?? title.value.original_name,
          ...title.characters,
        ].some(value => typeof value === "string" && normalizeSearch(value).includes(search))) &&
        (date === undefined || key === undefined || compare(title, {date, key}) > 0))
      .sort(compare);
    const page = matching.slice(0, 20);
    const credits = await Promise.all(page.map(async title => ({
      // Combined credits include basic metadata; title details load on demand.
      item: {...await this.summaryToItem(title.value, "", true), metadataOnly: true as const},
      characters: [...title.characters],
    })));
    const last = page.at(-1);
    return {
      person: this.person(actor),
      coStar,
      genres: [...genres].map(([id, name]) => ({id, name})).sort((a, b) => a.name.localeCompare(b.name) || a.id - b.id),
      credits,
      next: matching.length > page.length && last ? `${last.date}/${last.key}` : null,
    };
  }

  async extras(mediaType:MediaType,id:number):Promise<TitleExtras> {
    const root=`/${mediaType==="series"?"tv":"movie"}/${id}`;
    const data=await this.request<Record<string,unknown>>(root,{append_to_response:"videos",language:"en-US",include_video_language:"en,null"});
    const seasons=Array.isArray(data.seasons)?data.seasons.flatMap(s=>{const parsed=seasonSummarySchema.safeParse(s);return parsed.success?[{number:parsed.data.season_number,name:parsed.data.name,episodeCount:parsed.data.episode_count,airDate:releaseDate(parsed.data.air_date)}]:[];}):[];
    let videos=normalizeVideos(data.videos);
    if(!videos.length)videos=normalizeVideos(await this.request(`${root}/videos`,{language:""}));
    return {videos,seasons};
  }
  async season(id:number,number:number):Promise<SeasonExtras> {
    const data=await this.request<Record<string,unknown>>(`/tv/${id}/season/${number}`,{append_to_response:"videos",language:"en-US",include_video_language:"en,null"});
    const episodes=Array.isArray(data.episodes)?data.episodes.flatMap(e=>{const p=episodeSchema.safeParse(e);return p.success?[{number:p.data.episode_number,name:p.data.name,runtimeMinutes:p.data.runtime||null,rating:p.data.vote_count?p.data.vote_average??null:null,airDate:releaseDate(p.data.air_date)}]:[];}):[];
    let videos=normalizeVideos(data.videos);
    if(!videos.length)videos=normalizeVideos(await this.request(`/tv/${id}/season/${number}/videos`,{language:""}));
    return {videos,episodes};
  }
  async titleAliases(mediaType: MediaType, id: number): Promise<string[]> {
    const key = `title-aliases:${mediaType}:${id}`;
    const cached=await this.readCache(key);
    if(Array.isArray(cached)) return cached.filter((v):v is string=>typeof v==="string");
    const data = await this.request<{
      translations?: { translations?: Array<{ data?: { title?: string; name?: string } }> };
      alternative_titles?: { titles?: Array<{ title?: string }>; results?: Array<{ title?: string }> };
    }>(`/${mediaType === "series" ? "tv" : "movie"}/${id}`, {append_to_response:"translations,alternative_titles"});
    const translations = (data.translations?.translations ?? []).flatMap(t => [t.data?.title, t.data?.name]);
    const alternatives = (data.alternative_titles?.titles ?? data.alternative_titles?.results ?? []).map(t => t.title);
    const titles = [...new Set([...translations, ...alternatives].filter((v): v is string => typeof v === "string" && Boolean(v.trim())))];
    await this.writeCache(key,"metadata",titles,getConfig().TMDB_METADATA_CACHE_TTL_SECONDS);
    return titles;
  }
  readonly mode = "live" as const;
  private readonly baseUrl = "https://api.themoviedb.org/3";
  private readonly imageBaseUrl = "https://image.tmdb.org/t/p";
  private readonly inFlight=new Map<string,Promise<unknown>>();
  private readonly memoryCache=new Map<string,{value:unknown;expires:number;bytes:number}>();
  private memoryBytes=0;
  private lastPrune=0;
  private readonly titleInFlight=new Map<string,Promise<ContentItem|null>>();
  private activeRequests=0;
  private readonly requestWaiters:Array<()=>void>=[];

  constructor(private readonly token: string, private readonly db: NexDatabase = getDatabase()) {}

  async search(options: CatalogSearchOptions): Promise<ContentItem[]> {
    return (await this.searchPage(options)).items;
  }

  async searchPage(options: CatalogSearchOptions): Promise<{items: ContentItem[]; hasMore: boolean}> {
    const {query, region, page = 1, summaryOnly} = options;
    const normalized = normalizeSearch(query);
    const characters = Array.from(normalized).length;
    const eastAsianTitle = characters >= 2 && /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u.test(normalized);
    const verifyAliases = characters >= 4 || eastAsianTitle;
    const specificQuery = normalized.includes(" ") || characters >= 7 || eastAsianTitle;
    const canLookAhead = page <= 2 && specificQuery;
    const requestPage = (searchPage: number, searchQuery = query) =>
      this.request<{results?: Record<string, unknown>[]; total_pages?: number}>("/search/multi", {
        query: searchQuery, include_adult: "false", language: "en-US", page: String(searchPage), region,
      });
    const summaries = (results: Record<string, unknown>[] = []) => Promise.all(results
      .filter(raw => (raw.media_type === "movie" || raw.media_type === "tv") && Number.isInteger(raw.id) && Number(raw.id) > 0)
      .map(raw => this.summaryToItem(raw, region, true)));

    const first = await requestPage(canLookAhead ? 1 : page);
    const firstItems = await summaries(first.results);
    const exactKeys = new Set(firstItems.filter(item => searchRelevance(query, item) === 1).map(titleKey));
    const editionMatches = providerEditions.filter(edition => normalizeSearch(edition.title) === normalized);
    const useLookahead = canLookAhead && (exactKeys.size !== 1 || editionMatches.length > 0) && (first.total_pages ?? 0) > 1;
    const second = useLookahead || (canLookAhead && page === 2)
      ? await (page === 2 ? requestPage(2) : requestPage(2).catch(() => undefined))
      : undefined;
    const secondItems = await summaries(second?.results);
    const primary = canLookAhead && page === 2 && !useLookahead ? secondItems : firstItems;
    const lookahead = useLookahead ? secondItems : [];
    const found = new Map<string, ContentItem>();
    for (const item of [...primary, ...lookahead]) {
      if (!found.has(titleKey(item))) found.set(titleKey(item), item);
    }

    const aliases = new Map<string, string[]>();
    const aliasesFor = (item: ContentItem) => [
      ...(aliases.get(titleKey(item)) ?? []),
      ...editionMatches.filter(edition => edition.key === titleKey(item)).map(edition => edition.title),
    ];
    if (verifyAliases && (lookahead.length || !primary.some(item => searchRelevance(query, item) === 1))) {
      const needsVerification = (item: ContentItem) => searchRelevance(query, item) < .68;
      const weak = [...found.values()].filter(needsVerification);
      // Reserve two of four lookups for the next page. Otherwise a full first
      // page of opaque matches can spend the entire budget before lookahead.
      const shortlist = new Map<string, ContentItem>();
      const firstWeak = !specificQuery && primary.some(item => searchRelevance(query, item) >= .88) ? [] : weak;
      for (const item of [...lookahead.filter(needsVerification).slice(0, 2), ...firstWeak]) {
        shortlist.set(titleKey(item), item);
        if (shortlist.size === 4) break;
      }
      await Promise.all([...shortlist].map(async ([key, item]) => {
        aliases.set(key, await this.titleAliases(item.mediaType, item.id).catch(() => []));
      }));
    }
    if ((page === 1 || useLookahead) && ![...found.values()].some(item => searchRelevance(query, item, aliasesFor(item)) >= .68)) {
      // TMDB can miss a multiword title after one typo. Retrieve by a remaining
      // distinctive word, then require a strong full-title match locally.
      const words = [...new Set(normalized.split(" ").filter(word => word.length >= 5))]
        .sort((a, b) => b.length - a.length).slice(0, 2);
      if (normalized.includes(" ")) {
        const fallbacks = await Promise.all(words.map(word => requestPage(1, word).catch(() => ({results: []}))));
        for (const item of await summaries(fallbacks.flatMap(result => result.results ?? []))) {
          if (searchRelevance(query, item) >= .68 && !found.has(titleKey(item))) found.set(titleKey(item), item);
        }
      }
    }
    if((page === 1 || useLookahead) && found.size < 3 && query.trim().length >= 5){
      // A small encountered-title cache helps typos without mirroring TMDB or
      // inventing corrected titles. Never use cached availability as a fresh claim.
      const cached=await this.db.select({payload:tmdbCache.payloadJson}).from(tmdbCache).where(and(like(tmdbCache.cacheKey,`title:%:${region}`),gt(tmdbCache.expiresAt,new Date()))).orderBy(desc(tmdbCache.updatedAt)).limit(300).catch(() => []);
      for (const row of cached) {
        try {
          const parsed = contentItemSchema.safeParse(JSON.parse(row.payload));
          if (parsed.success && searchRelevance(query, parsed.data) >= .68 && !found.has(titleKey(parsed.data))) {
            found.set(titleKey(parsed.data), {...parsed.data, availability: []});
          }
        } catch {/* Invalid cached metadata is not a search result. */}
      }
    }
    const ranked = rankSearch(query, [...found.values()], aliasesFor);
    if (useLookahead) {
      // Only exact matches can move forward from page two. Keep other
      // provider matches in the first-page pool, including opaque aliases.
      const primaryKeys = new Set(primary.map(titleKey));
      const deferred = new Set(lookahead
        .filter(item => !primaryKeys.has(titleKey(item)) && searchRelevance(query, item, aliasesFor(item)) < .97)
        .map(titleKey));
      ranked.sort((a, b) => Number(deferred.has(titleKey(a))) - Number(deferred.has(titleKey(b))));
    }
    const start = useLookahead ? (page - 1) * 20 : 0;
    const selected = ranked.slice(start, start + 20).map(item => {
      if (normalizeSearch(item.title) === normalized) return item;
      const matchedTitle = [item.originalTitle, ...aliasesFor(item)]
        .find(alias => alias && normalizeSearch(alias) === normalized);
      return matchedTitle ? {...item, matchedTitle} : item;
    });
    const totalPages = (second ?? first).total_pages ?? 0;
    const searchedThrough = useLookahead && second ? 2 : page;
    const hasMore = totalPages > searchedThrough || (useLookahead && ranked.length > start + 20);
    if (summaryOnly) return {items: selected, hasMore};
    await this.prefetchTitleCache(selected, region);
    const items = await Promise.all(selected.map(async item => await this.getTitle(item.mediaType, item.id, region) ?? item));
    return {items, hasMore};
  }

  async discover(options: DiscoverOptions): Promise<ContentItem[]> {
    const types: MediaType[] = options.mediaType && options.mediaType !== "any" ? [options.mediaType] : ["movie", "series"];
    const results = await Promise.all(types.map(async (mediaType) => {
      const params: Record<string, string> = {
        include_adult: "false", language: "en-US", page: String(options.page ?? 1), sort_by: options.sortBy ?? "vote_average.desc",
        "vote_count.gte": String(options.minVoteCount??80), watch_region: options.region,
      };
      const dateField=mediaType==='series'?'first_air_date':'primary_release_date';
      if(options.minYear)params[`${dateField}.gte`]=`${options.minYear}-01-01`;
      if(options.maxYear)params[`${dateField}.lte`]=`${options.maxYear}-12-31`;
      if(options.minRating)params['vote_average.gte']=String(options.minRating);
      if (options.providerIds?.length) {
        params.with_watch_providers = options.providerIds.join("|");
        params.with_watch_monetization_types = "flatrate|free|ads";
      }
      if (options.maxRuntimeMinutes) params["with_runtime.lte"] = String(options.maxRuntimeMinutes);
      if (options.minRuntimeMinutes) params["with_runtime.gte"] = String(options.minRuntimeMinutes);
      if(options.originalLanguages?.length)params.with_original_language=options.originalLanguages.join("|");
      if(options.originCountries?.length)params.with_origin_country=options.originCountries.join("|");
      if (options.genres?.length) {
        const list = await this.request<{ genres: Array<{ id: number; name: string }> }>(`/genre/${mediaType === "series" ? "tv" : "movie"}/list`, { language: "en-US" });
        const ids = list.genres.filter((g)=>options.genres!.some((name)=>matchesGenre(name,g.name))).map((g)=>g.id);
        if (!ids.length) return [];
        if (ids.length) params.with_genres = ids.join(options.genreMatch==="all"?",":"|");
      }
      if (options.keywords?.length) {
        const ids=await Promise.all(options.keywords.slice(0,2).map(async keyword=>{
          const terms=conceptTerms(keyword).slice(0,6);
          const matches=await Promise.all(terms.map(async term=>{
            const result=await this.request<{results:Array<{id:number;name:string}>}>("/search/keyword",{query:term,page:"1"});
            return result.results.filter(k=>terms.some(t=>k.name.toLowerCase()===t.toLowerCase())).map(k=>k.id);
          }));
          return matches.flat();
        }));
        const verified=[...new Set(ids.flat())];
        if(!verified.length) return [];
        params.with_keywords=verified.join("|");
      }
      const payload = await this.request<{ results?: Record<string, unknown>[] }>(`/discover/${mediaType === "series" ? "tv" : "movie"}`, params);
      await this.prefetchTitleCache((payload.results??[]).slice(0,options.limit??12).map(r=>({mediaType,id:Number(r.id)})),options.region);
      const hydrated=await Promise.allSettled((payload.results ?? []).slice(0, options.limit ?? 12).map((result) => this.summaryToItem({ ...result, media_type: mediaType === "series" ? "tv" : "movie" }, options.region)));
      return hydrated.flatMap(r=>r.status === "fulfilled"?[r.value]:[]);
    }));
    return results.flat();
  }

  async getTitle(mediaType: MediaType, id: number, region: string, ownedProviderIds: number[] = []): Promise<ContentItem | null> {
    const key = `title:${mediaType}:${id}:${region}`;
    let pending=this.titleInFlight.get(key);
    if(!pending) {pending=this.loadTitle(mediaType,id,region);this.titleInFlight.set(key,pending);}
    try {const item=await pending;return item?this.markOwned(item,ownedProviderIds):null;}
    finally {if(this.titleInFlight.get(key)===pending)this.titleInFlight.delete(key);}
  }

  private async loadTitle(mediaType: MediaType,id:number,region:string):Promise<ContentItem|null> {
    const key = `title:${mediaType}:${id}:${region}`;
    // Older entries merged free and ad-supported offers into subscriptions.
    const offersKey = `availability:v2:${mediaType}:${id}:${region}`;
    const [metadata, offers] = await Promise.all([this.readCache(key), this.readCache(offersKey)]);
    const cached = contentItemSchema.safeParse(metadata);
    const cachedOffers = regionalAvailabilitySchema.safeParse(offers);
    const path = `/${mediaType === "series" ? "tv" : "movie"}/${id}`;
    if (cached.success && (mediaType !== "series" || cached.data.seasonCount !== undefined) &&
      (cached.data.releaseDate !== undefined || (cached.data.year ?? 9999) < new Date().getUTCFullYear())) {
      const [item, regional] = await Promise.all([
        this.fillMissingOverview(cached.data),
        cachedOffers.success ? cachedOffers.data : this.loadWatchOffers(path, region),
      ]);
      if (item !== cached.data) await this.writeCache(key, "metadata", item, getConfig().TMDB_METADATA_CACHE_TTL_SECONDS);
      if (regional && !cachedOffers.success) {
        await this.writeCache(offersKey, "availability", regional, getConfig().TMDB_AVAILABILITY_CACHE_TTL_SECONDS);
      }
      return this.withRegionalOffers(item, regional);
    }
    try {
      const detail = await this.request<Record<string, unknown>>(path, { append_to_response: "credits,keywords,watch/providers", language: "en-US" });
      const [item, regional] = await Promise.all([
        this.fillMissingOverview(this.detailToItem(detail, mediaType)),
        this.regionalOffers(detail["watch/providers"], region) ?? this.loadWatchOffers(path, region),
      ]);
      await this.writeCaches([
        {key, kind:"metadata", payload:item, ttlSeconds:getConfig().TMDB_METADATA_CACHE_TTL_SECONDS},
        ...(regional ? [{key:offersKey, kind:"availability", payload:regional, ttlSeconds:getConfig().TMDB_AVAILABILITY_CACHE_TTL_SECONDS}] : []),
      ]);
      return this.withRegionalOffers(item, regional);
    } catch (error) {
      if (error instanceof TmdbError && error.status === 404) return null;
      throw error;
    }
  }

  private async fillMissingOverview(item:ContentItem):Promise<ContentItem> {
    if(item.overview.trim()||item.overviewFallbackChecked||!item.originalLanguage)return item;
    try {
      const data=await this.request<{translations?:Array<{iso_639_1:string;data?:{overview?:string}}>}>(`/${item.mediaType==='series'?'tv':'movie'}/${item.id}/translations`,{});
      for(const language of [...new Set(['en','ro',item.originalLanguage])]) {
        const translation=data.translations?.find(t=>t.iso_639_1===language&&t.data?.overview?.trim());
        if(translation)return {...item,overview:translation.data!.overview!.trim(),overviewLanguage:language,overviewFallbackChecked:true};
      }
      return {...item,overviewFallbackChecked:true};
    } catch { return item; } // A failed optional translation must not hide valid title metadata.
  }

  async getProviders(region: string): Promise<Array<{ id: number; name: string; logoUrl: string | null }>> {
    const key = `providers:${region}`;
    const cached = await this.readCache(key);
    if (Array.isArray(cached)) return cached as Array<{ id: number; name: string; logoUrl: string | null }>;
    const payload = await this.request<{ results?: Array<{ provider_id: number; provider_name: string; logo_path?: string }> }>("/watch/providers/movie", { watch_region: region, language: "en-US" });
    const providers = (payload.results ?? []).map((entry) => ({ id: entry.provider_id, name: entry.provider_name, logoUrl: entry.logo_path ? `${this.imageBaseUrl}/w92${entry.logo_path}` : null }));
    await this.writeCache(key, "providers", providers, getConfig().TMDB_METADATA_CACHE_TTL_SECONDS);
    return providers;
  }

  async related(mediaType: MediaType, id: number, region: string,limit=6,page=1): Promise<ContentItem[]> {
    const payload = await this.request<{ results: Array<Record<string,unknown>> }>(`/${mediaType === "series" ? "tv" : "movie"}/${id}/recommendations`, { language: "en-US",page:String(page) });
    const rows=payload.results.slice(0,Math.min(20,Math.max(1,limit)));
    await this.prefetchTitleCache(rows.map(r=>({mediaType,id:Number(r.id)})),region);
    const found=await Promise.allSettled(rows.map((r)=>this.summaryToItem({ ...r, media_type: mediaType === "series" ? "tv" : "movie" },region)));
    return found.flatMap(r=>r.status==='fulfilled'?[r.value]:[]);
  }

  private async summaryToItem(value: Record<string, unknown>, region: string, summaryOnly = false): Promise<ContentItem> {
    const mediaType: MediaType = value.media_type === "tv" ? "series" : "movie";
    const id = Number(value.id);
    const detailed = !summaryOnly && Number.isFinite(id) ? await this.getTitle(mediaType, id, region) : null;
    if (detailed) return detailed;
    const title = String(value.title ?? value.name ?? "Untitled");
    return tmdbResultSchema.pipe(contentItemSchema).parse({
      id, mediaType, title, originalTitle: String(value.original_title ?? value.original_name ?? title), overview: String(value.overview ?? ""),
      releaseDate:releaseDate(value.release_date ?? value.first_air_date),
      year: this.year(value.release_date ?? value.first_air_date), runtimeMinutes: null, rating: Number(value.vote_count)>0&&typeof value.vote_average === "number" ? value.vote_average : null,
      voteCount: Number(value.vote_count ?? 0),
      popularity: Number(value.popularity ?? 0), posterUrl: this.image(value.poster_path, "w500"), backdropUrl: this.image(value.backdrop_path, "w1280"),
      genres: [], genreIds: Array.isArray(value.genre_ids) ? value.genre_ids.map(Number) : [], moods: [], keywords: [], cast: [], director: null,
      originalLanguage: typeof value.original_language === "string" ? value.original_language : null, availability: [],
    });
  }

  private async loadWatchOffers(path: string, region: string): Promise<RegionalAvailability | null> {
    try {
      return this.regionalOffers(await this.fetchRequest<unknown>(`${path}/watch/providers`, {}), region);
    } catch {
      return null;
    }
  }

  private regionalOffers(payload: unknown, region: string): RegionalAvailability | null {
    const envelope = z.object({results:z.record(z.string(), z.unknown())}).safeParse(payload);
    if (!envelope.success) return null;
    if (!Object.hasOwn(envelope.data.results, region)) return {availability:[]};
    const regional = watchRegionSchema.safeParse(envelope.data.results[region]);
    if (!regional.success) return null;
    const availability = offerTypes.flatMap(([bucket, access]) => {
      const offers = regional.data[bucket] ?? [];
      const unique = new Map(offers.map(offer => [offer.provider_id, offer]));
      return [...unique.values()].map(offer => ({
        providerId: offer.provider_id,
        providerName: offer.provider_name,
        logoUrl: this.image(offer.logo_path, "w92"),
        access,
        owned: false,
      }));
    });
    const link = regional.data.link;
    return {availability, availabilityLink: link?.startsWith("https://") && URL.canParse(link) ? link : undefined};
  }

  private withRegionalOffers(item: ContentItem, regional: RegionalAvailability | null): ContentItem {
    return {
      ...item,
      availabilityLink: undefined,
      ...(regional ? {...regional, availabilityStatus:"reported" as const} : unavailable),
    };
  }

  private detailToItem(value: Record<string, any>, mediaType: MediaType): ContentItem {
    const crew: Array<Record<string, unknown>> = value.credits?.crew ?? [];
    const castCredits = this.normalizeCast(value.credits?.cast);
    const keywords = value.keywords?.keywords ?? value.keywords?.results ?? [];
    return contentItemSchema.parse({
      id: Number(value.id), mediaType, title: String(value.title ?? value.name), originalTitle: String(value.original_title ?? value.original_name ?? value.title ?? value.name),
      overview: String(value.overview ?? ""), year: this.year(value.release_date ?? value.first_air_date),
      releaseDate:releaseDate(value.release_date ?? value.first_air_date),
      runtimeMinutes: Number(value.runtime ?? value.episode_run_time?.[0]) || null, seasonCount: mediaType === 'series' && Number.isInteger(value.number_of_seasons) ? value.number_of_seasons : null, rating: Number(value.vote_average) || null, popularity: Number(value.popularity ?? 0),
      voteCount: Number(value.vote_count ?? 0), countries: (value.production_countries ?? []).map((c: any)=>String(c.iso_3166_1)), collection: value.belongs_to_collection?.name ?? null,
      posterUrl: this.image(value.poster_path, "w500"), backdropUrl: this.image(value.backdrop_path, "w1280"),
      genres: (value.genres ?? []).map((g: any) => String(g.name)), genreIds: (value.genres ?? []).map((g: any) => Number(g.id)), moods: [],
      keywords: keywords.slice(0, 40).map((k: any) => String(k.name)), cast: (value.credits?.cast ?? []).slice(0, 8).map((c: any) => String(c.name)),
      castCredits: castCredits?.slice(0, 16), castCount: castCredits?.length,
      director: (crew.find((c) => c.job === "Director")?.name as string | undefined) ?? null,
      originalLanguage: typeof value.original_language === "string" ? value.original_language : null, availability: [],
    });
  }

  private markOwned(item: ContentItem, providerIds: number[]): ContentItem {
    return { ...item, availability: item.availability.map((entry) => ({ ...entry, owned: providerIds.includes(entry.providerId) })) };
  }

  private image(path: unknown, size: string): string | null {
    return typeof path === "string" && path ? `${this.imageBaseUrl}/${size}${path}` : null;
  }

  private year(value: unknown): number | null {
    if (typeof value !== "string") return null;
    const year = Number(value.slice(0, 4));
    return Number.isFinite(year) ? year : null;
  }

  private async request<T>(path: string, params: Record<string, string>): Promise<T> {
    // Detailed title metadata already has a normalized, country-keyed cache.
    // Persisting the giant raw credits/providers response duplicates every write.
    const cacheable=/^\/(genre\/|search\/|discover\/)|\/(recommendations|videos|release_dates|translations|credits)$/.test(path)||Boolean(params.append_to_response && params.append_to_response!=='credits,keywords,watch/providers');
    const key=`request:${createHash("sha256").update(JSON.stringify([path,Object.entries(params).sort()])).digest("hex")}`;
    if(!cacheable)return this.fetchRequest<T>(path,params);
    const pending=this.inFlight.get(key);if(pending)return pending as Promise<T>;
    const task=(async()=>{
      const cached=await this.readCache(key);if(cached)return cached as T;
      const value=await this.fetchRequest<T>(path,params);
      const ttl=params.append_to_response==="videos"?getConfig().TMDB_METADATA_CACHE_TTL_SECONDS:path.startsWith("/genre/")||path==="/search/keyword"||path.endsWith('/translations')?86400:path.endsWith("/recommendations")||path.endsWith('/release_dates')?3600:300;
      await this.writeCache(key,"public_request",value,ttl);return value;
    })();
    if(this.inFlight.size<128)this.inFlight.set(key,task);
    try{return await task;}finally{if(this.inFlight.get(key)===task)this.inFlight.delete(key);}
  }

  private async fetchRequest<T>(path: string, params: Record<string,string>):Promise<T>{
    if(this.activeRequests>=8) await new Promise<void>(resolve=>this.requestWaiters.push(resolve));
    else this.activeRequests++;
    try {
    const url = new URL(`${this.baseUrl}${path}`);
    Object.entries(params).forEach(([key, value]) => url.searchParams.set(key, value));
    const response = await fetch(url, { headers: { Authorization: `Bearer ${this.token}`, Accept: "application/json" }, signal: AbortSignal.timeout(12000) });
    if (!response.ok) throw new TmdbError(response.status);
    return await response.json() as T;
    } finally {
      const next=this.requestWaiters.shift();
      if(next)next();else this.activeRequests--;
    }
  }

  private async prefetchTitleCache(items:Array<{mediaType:MediaType;id:number}>,region:string){
    const now=Date.now();
    const keys=[...new Set(items.filter(i=>Number.isInteger(i.id)&&i.id>0).flatMap(i=>[`title:${i.mediaType}:${i.id}:${region}`,`availability:v2:${i.mediaType}:${i.id}:${region}`]))]
      .filter(key=>(this.memoryCache.get(key)?.expires??0)<=now);
    if(!keys.length)return;
    // One database round trip per candidate batch, rather than two per title.
    const rows=await this.db.select().from(tmdbCache).where(and(inArray(tmdbCache.cacheKey,keys),gt(tmdbCache.expiresAt,new Date()))).catch(()=>[]);
    for(const key of keys)this.rememberCache(key,null,now+5000);
    for(const row of rows){try{this.rememberCache(row.cacheKey,JSON.parse(row.payloadJson),+row.expiresAt);}catch{/* Invalid cache entries are refetched. */}}
  }

  private async readCache(key: string): Promise<unknown | null> {
    const memory=this.memoryCache.get(key);
    if(memory&&memory.expires>Date.now()){
      this.memoryCache.delete(key);this.memoryCache.set(key,memory);return memory.value;
    }
    this.forgetCache(key);
    const rows = await this.db.select().from(tmdbCache).where(and(eq(tmdbCache.cacheKey, key), gt(tmdbCache.expiresAt, new Date()))).limit(1).catch(()=>[]);
    if (!rows[0]) return null;
    try { const value=JSON.parse(rows[0].payloadJson);this.rememberCache(key,value,+rows[0].expiresAt);return value; } catch { return null; }
  }

  private rememberCache(key:string,value:unknown,expires:number){
    this.forgetCache(key);
    const bytes=Buffer.byteLength(JSON.stringify(value));
    // Six shelves need more than 256 title/availability/request entries. Bound
    // both count and bytes, with LRU reuse, rather than thrashing each batch.
    if(bytes>8*1024*1024)return;
    while(this.memoryCache.size>=1024 || this.memoryBytes+bytes>8*1024*1024)this.forgetCache(this.memoryCache.keys().next().value!);
    this.memoryCache.set(key,{value,bytes,expires:Math.min(expires,Date.now()+60000)});
    this.memoryBytes+=bytes;
  }

  private forgetCache(key:string){
    this.memoryBytes-=this.memoryCache.get(key)?.bytes??0;this.memoryCache.delete(key);
  }

  private async writeCache(key: string, kind: string, payload: unknown, ttlSeconds: number): Promise<void> {
    return this.writeCaches([{key,kind,payload,ttlSeconds}]);
  }

  private async writeCaches(entries:Array<{key:string;kind:string;payload:unknown;ttlSeconds:number}>):Promise<void>{
    const now = new Date();
    for(const e of entries)this.rememberCache(e.key,e.payload,now.getTime()+e.ttlSeconds*1000);
    try {
    if(+now-this.lastPrune>3600000){this.lastPrune=+now;await this.db.delete(tmdbCache).where(lt(tmdbCache.expiresAt,now));}
    await this.db.insert(tmdbCache).values(entries.map(e=>({cacheKey:e.key,kind:e.kind,payloadJson:JSON.stringify(e.payload),expiresAt:new Date(+now+e.ttlSeconds*1000),createdAt:now,updatedAt:now})))
      .onConflictDoUpdate({ target: tmdbCache.cacheKey, set: { payloadJson: sql`excluded.payload_json`, expiresAt: sql`excluded.expires_at`, updatedAt: now } });
    } catch { /* Public metadata remains usable when cache persistence fails. */ }
  }
}

export class TmdbError extends Error {
  constructor(public readonly status: number) { super(`TMDB request failed (${status})`); }
}

export function createTmdbRepository(): TmdbRepository {
  const token = getConfig().TMDB_READ_ACCESS_TOKEN;
  return token ? new LiveTmdbRepository(token) : new FixtureTmdbRepository();
}
