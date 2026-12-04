import { and, eq, gt, lt, or, sql, desc, inArray, isNull } from "drizzle-orm";
import type { ContentItem } from "../../domain/types.js";
import { randomUUID } from "node:crypto";
import { getConfig } from "../../config.js";
import { channels, channelFavorites, epgPrograms, epgSyncRuns, epgTmdbMatches } from "../../db/schema.js";
import { getDatabase, type NexDatabase } from "../../db/client.js";
import { createTmdbRepository, type TmdbRepository } from "../../repositories/tmdb-repository.js";
import { createEpgProvider, type EpgProvider } from "./provider.js";
import { bestEpgMatch, type MatchResult } from "./matcher.js";
import { normalizeEpgTitle, type NormalizedProgram } from "./xmltv.js";
import {localDayWindow} from '../tv-window.js';
import { EpgSyncError, syncErrorCode, retrySnapshot } from './sync-error.js';

export class EpgService {
  async programmeDetails(id:string,country:string) {
    const row=(await this.db.select({program:epgPrograms,channel:channels}).from(epgPrograms)
      .innerJoin(channels,eq(channels.id,epgPrograms.channelId)).where(and(eq(epgPrograms.id,id),eq(channels.country,country))).limit(1))[0];
    if(!row)throw new Error('PROGRAM_NOT_FOUND');
    const p=row.program;
    let title:ContentItem|null=null;
    if(p.matchedTmdbId&&p.matchedMediaType&&(p.matchConfidence??0)>=.85){
      try{title=await this.catalog.getTitle(p.matchedMediaType as 'movie'|'series',p.matchedTmdbId,country);}catch{/* EPG details and reminders remain available. */}
    }
    return {description:p.description||title?.overview||null,subtitle:p.subtitle,category:p.category,
      cast:title?.cast??[],castScope:title?.mediaType??null,year:title?.year??p.year,genres:title?.genres??[]};
  }
  constructor(private readonly db: NexDatabase = getDatabase(), private readonly provider: EpgProvider = createEpgProvider(), private readonly catalog: TmdbRepository = createTmdbRepository()) {}

  async guide(userId:string,country:string,start:Date,end:Date,search='',offset=0,favoritesOnly=false,orderOverrides:Record<string,boolean>={},channelIds?:string[],now=new Date()){
    const favorite=sql<boolean>`exists(select 1 from channel_favorites f where f.channel_id=${channels.id} and f.user_id=${userId})`.mapWith(Boolean);
    // A browsing session keeps its old order while favorite mutations persist.
    // This affects only public channel ordering, never ownership or country scope.
    const entries=Object.entries(orderOverrides);
    const orderingFavorite=entries.length?sql`case ${sql.join(entries.map(([id,value])=>sql`when ${channels.id}=${id} then ${value?1:0}`),sql` `)} else ${favorite} end`:favorite;
    // Keep the channel roster stable across time windows. An empty six-hour
    // window must not reorder pagination or hide a channel with later listings.
    const retained=sql<boolean>`exists(select 1 from epg_programs p where p.channel_id=${channels.id} and p.end_at > ${+now})`;
    const page=await this.db.select({id:channels.id,name:channels.displayName,logoUrl:channels.logoUrl,favorite}).from(channels)
      .where(and(eq(channels.country,country),eq(channels.active,true),channelIds?inArray(channels.id,channelIds):retained,sql`instr(lower(${channels.displayName}),lower(${search}))>0`,favoritesOnly?orderingFavorite:undefined))
      .orderBy(desc(orderingFavorite),channels.displayName,channels.id).limit(21).offset(channelIds?0:offset);
    const selected=page.slice(0,20);
    const programs=selected.length?await this.db.select({id:epgPrograms.id,channelId:epgPrograms.channelId,title:epgPrograms.title,startAt:epgPrograms.startAt,endAt:epgPrograms.endAt,description:epgPrograms.description})
      .from(epgPrograms).where(and(inArray(epgPrograms.channelId,selected.map(c=>c.id)),lt(epgPrograms.startAt,end),gt(epgPrograms.endAt,start)))
      .orderBy(epgPrograms.channelId,epgPrograms.startAt,epgPrograms.id):[];
    const grouped=new Map<string,typeof programs>();
    for(const p of programs){const group=grouped.get(p.channelId)??[];group.push(p);grouped.set(p.channelId,group);}
    const coverage=channelIds?undefined:await this.guideCoverage(country,now);
    return {
      channels:selected.map(c=>({...c,programs:(grouped.get(c.id)??[]).map(p=>({...p,channel:{id:c.id,name:c.name},favorite:c.favorite}))})),
      hasMore:page.length>20,start:start.toISOString(),end:end.toISOString(),
      ...coverage,
    };
  }

  private async guideCoverage(country:string,now:Date){
    const sourceId=`iptv-org:${country}`;
    const [ends,latest,successful]=await Promise.all([
      this.db.select({end:sql<number>`max(${epgPrograms.endAt})`.mapWith(Number)}).from(channels)
        .innerJoin(epgPrograms,eq(channels.id,epgPrograms.channelId))
        .where(and(eq(channels.country,country),eq(channels.active,true),gt(epgPrograms.endAt,now)))
        .groupBy(channels.id).orderBy(sql`max(${epgPrograms.endAt}) desc`),
      this.db.select({status:epgSyncRuns.status}).from(epgSyncRuns).where(eq(epgSyncRuns.sourceId,sourceId))
        .orderBy(desc(epgSyncRuns.startedAt)).limit(1),
      this.db.select({finishedAt:epgSyncRuns.finishedAt}).from(epgSyncRuns)
        .where(and(eq(epgSyncRuns.sourceId,sourceId),eq(epgSyncRuns.status,'success')))
        .orderBy(desc(epgSyncRuns.startedAt)).limit(1),
    ]);
    // Keep an outlying channel from opening days with nearly empty listings.
    // A guide with just one listed channel can still show that channel's days.
    const needed=ends.length===1?1:Math.max(2,Math.ceil(ends.length*.1));
    const iso=(end:number|undefined)=>end===undefined?null:new Date(end).toISOString();
    const lastSuccess=successful[0]?.finishedAt;
    return {
      coverageEnd:iso(ends[needed-1]?.end),
      coverage:{
        lastProgrammeEnd:iso(ends[0]?.end),channelsWithListings:ends.length,
        lastSuccessfulSyncAt:lastSuccess?.toISOString()??null,
        syncStale:latest[0]?.status==='failed'||Boolean(lastSuccess&&+now-+lastSuccess>30*3600000),
      },
    };
  }

  async chatChannels(country:string){
    return this.db.select({id:channels.id,name:channels.displayName}).from(channels).where(and(eq(channels.country,country),eq(channels.active,true)));
  }
  async broadcastDetails(id:string,country:string){
    const [row]=await this.db.select({program:epgPrograms,channelName:channels.displayName}).from(epgPrograms).innerJoin(channels,eq(channels.id,epgPrograms.channelId))
      .where(and(eq(epgPrograms.id,id),eq(channels.country,country),eq(channels.active,true))).limit(1);
    return row?{title:row.program.title,description:row.program.description,subtitle:row.program.subtitle,channelName:row.channelName,startAt:row.program.startAt,endAt:row.program.endAt}:null;
  }

  async nextBroadcast(anchor:{id:string;title:string;startAt:string},country:string,userId:string){
    const [row]=await this.db.select({program:epgPrograms}).from(epgPrograms)
      .innerJoin(channels,eq(channels.id,epgPrograms.channelId))
      .where(and(eq(epgPrograms.id,anchor.id),eq(channels.country,country),eq(channels.active,true))).limit(1);
    if(!row||row.program.title!==anchor.title||row.program.startAt.toISOString()!==anchor.startAt)return {stale:true as const,programs:[]};
    const p=row.program;
    const programs=await this.listWindow(p.endAt,new Date(+p.endAt+48*3600000),country,userId,{channelId:p.channelId});
    return {stale:false as const,programs:programs.filter(next=>+next.startAt>=+p.endAt).sort((a,b)=>+a.startAt-+b.startAt||a.id.localeCompare(b.id)).slice(0,1)};
  }

  async reminderCandidates(country:string,date:string,timezone:string) {
    const window=localDayWindow(date,timezone);
    // Complete country/day query, independent of favorites and the 100-card TV page.
    return this.db.select({id:epgPrograms.id,title:epgPrograms.title,startAt:epgPrograms.startAt,
      channelName:channels.displayName}).from(epgPrograms).innerJoin(channels,eq(channels.id,epgPrograms.channelId))
      .where(and(eq(channels.country,country),eq(channels.active,true),gt(epgPrograms.startAt,new Date()),
        sql`${epgPrograms.startAt} >= ${+window.start}`,lt(epgPrograms.startAt,window.end)))
      .orderBy(epgPrograms.startAt,epgPrograms.id);
  }

  async broadcastsForTitle(item: ContentItem, country: string, now = new Date()) {
    // Lookup all matching channels, not the first 100 programmes in the TV feed.
    const aliases=[...new Set([item.title,item.originalTitle,...await this.catalog.titleAliases?.(item.mediaType,item.id)??[]].filter((v):v is string=>Boolean(v)))];
    const rows=await this.db.select({program:epgPrograms,channel:{id:channels.id,name:channels.displayName}}).from(epgPrograms).innerJoin(channels,eq(channels.id,epgPrograms.channelId)).where(and(
      eq(channels.country,country),eq(channels.active,true),gt(epgPrograms.endAt,now),lt(epgPrograms.startAt,new Date(+now+14*86400000)),
      or(and(eq(epgPrograms.matchedTmdbId,item.id),eq(epgPrograms.matchedMediaType,item.mediaType)),and(isNull(epgPrograms.matchedTmdbId),inArray(epgPrograms.title,aliases)))
    )).orderBy(epgPrograms.startAt,channels.displayName,epgPrograms.id).limit(100);
    return rows.filter(({program:p})=>{
      if(p.matchedTmdbId===item.id&&p.matchedMediaType===item.mediaType&&(p.matchConfidence??0)>=.72)return true;
      // Exact translated title AND year protect against remakes and sequels.
      if(!p.year||p.year!==item.year)return false;
      return aliases.some(title=>bestEpgMatch({...p,channelExternalId:p.channelId},[{...item,title}])!==null);
    }).map(({program:p,channel})=>({...p,channel}));
  }

  async sync(now = new Date()): Promise<{ sourceId: string; importedRows: number; deletedRows: number }> {
    const config = getConfig();
    const minDate = new Date(now.getTime() - config.EPG_RETENTION_PAST_DAYS * 86_400_000);
    const maxDate = new Date(now.getTime() + config.EPG_RETENTION_FUTURE_DAYS * 86_400_000);
    // Retention must still run when an upstream feed is unavailable.
    const expired = await this.db.delete(epgPrograms).where(or(lt(epgPrograms.endAt,minDate),gt(epgPrograms.startAt,maxDate))).returning({id:epgPrograms.id});
    const runId = randomUUID();
    await this.db.update(epgSyncRuns).set({ status:"failed",errorCode:"SYNC_LEASE_EXPIRED",finishedAt:now }).where(and(eq(epgSyncRuns.sourceId,this.provider.sourceId),eq(epgSyncRuns.status,"running"),lt(epgSyncRuns.startedAt,new Date(now.getTime()-15*60_000))));
    try { await this.db.insert(epgSyncRuns).values({ id: runId, sourceId: this.provider.sourceId, status: "running", startedAt: now }); }
    catch { throw new Error("EPG_SYNC_BUSY_OR_UNAVAILABLE"); }
    let stage = 'load';
    let snapshotBytes=0,programCount=0;
    try {
      const favorites=await this.db.selectDistinct({externalId:channels.externalId}).from(channelFavorites).innerJoin(channels,eq(channels.id,channelFavorites.channelId)).where(eq(channels.sourceId,this.provider.sourceId));
      const parsed = await this.provider.load({preferredExternalIds:new Set(favorites.map(f=>f.externalId))});
      if (!parsed.programs.some((p)=>p.endAt>now&&p.startAt<=maxDate)) throw new Error("EPG_STALE_FEED");
      const channelIds = new Map<string, string>();
      const channelRows=parsed.channels.map(channel=>{
        const id = `${this.provider.sourceId}:${channel.externalId}`;
        channelIds.set(channel.externalId, id);
        return { id, sourceId: this.provider.sourceId, country: this.provider.country ?? "RO", ...channel };
      });
      stage = 'match';
      let importedRows = 0;
      let matchesAttempted = 0;
      const rows: Array<typeof epgPrograms.$inferInsert> = [];
      const localMatches = new Map<string, MatchResult | null>();
      for (const program of parsed.programs.filter((p) => p.endAt >= minDate && p.startAt <= maxDate)) {
        const channelId = channelIds.get(program.channelExternalId);
        if (!channelId) continue;
        const id = `${this.provider.sourceId}:${program.sourceProgramId}`;
        const key = `${normalizeEpgTitle(program.title)}:${program.year}:${program.category}`;
        if (!localMatches.has(key) && /movie|film|serial|series/i.test(program.category ?? "") && matchesAttempted < config.EPG_MAX_MATCHES_PER_SYNC) {
          matchesAttempted++;
          localMatches.set(key, await this.resolveMatch(program).catch(() => null));
        }
        const match = localMatches.get(key);
        rows.push({ id, sourceId: this.provider.sourceId, sourceProgramId: program.sourceProgramId, channelId, title: program.title, subtitle: program.subtitle, description: program.description, startAt: program.startAt, endAt: program.endAt, category: program.category, language: program.language, year: program.year, matchedTmdbId: match?.tmdbId, matchedMediaType: match?.mediaType, matchConfidence: match?.confidence, updatedAt: now });
        importedRows += 1;
      }
      if (!rows.length) throw new Error("EPG_NO_CURRENT_PROGRAMS");
      stage = 'snapshot';
      // One non-interactive atomic batch, not hundreds of HTTP round trips while
      // holding SQLite's writer lock. Small statements still respect bind limits.
      const deactivate = this.db.update(channels).set({active:false}).where(eq(channels.sourceId,this.provider.sourceId));
      const channelWrites = [];
      const programWrites = [];
        for(let i=0;i<channelRows.length;i+=50)channelWrites.push(this.db.insert(channels).values(channelRows.slice(i,i+50)).onConflictDoUpdate({target:[channels.sourceId,channels.externalId],set:{active:true,displayName:sql`excluded.display_name`,logoUrl:sql`excluded.logo_url`,language:sql`excluded.language`,canonicalId:sql`excluded.canonical_id`,updatedAt:now}}));
        for (let i = 0; i < rows.length; i += 40) {
          programWrites.push(this.db.insert(epgPrograms).values(rows.slice(i, i + 40)).onConflictDoUpdate({ target: [epgPrograms.sourceId, epgPrograms.sourceProgramId], set: {
            title: sql`excluded.title`, description: sql`excluded.description`, subtitle:sql`excluded.subtitle`, category:sql`excluded.category`,language:sql`excluded.language`,year:sql`excluded.year`,endAt: sql`excluded.end_at`, updatedAt: now,
            matchedTmdbId: sql`coalesce(excluded.matched_tmdb_id, epg_programs.matched_tmdb_id)`, matchedMediaType: sql`coalesce(excluded.matched_media_type, epg_programs.matched_media_type)`, matchConfidence: sql`coalesce(excluded.match_confidence, epg_programs.match_confidence)`,
          } }));
        }
        // Remove replaced schedules only after the complete new snapshot has been imported.
      const removeReplaced = this.db.delete(epgPrograms).where(and(eq(epgPrograms.sourceId, this.provider.sourceId), gt(epgPrograms.endAt, now), lt(epgPrograms.updatedAt, now)));
      const snapshot=[deactivate, ...channelWrites, ...programWrites, removeReplaced] as const;
      snapshotBytes=Buffer.byteLength(JSON.stringify(snapshot.map(q=>q.toSQL())));programCount=rows.length;
      await retrySnapshot(()=>this.db.batch([...snapshot]));
      stage = 'finalize';
      const removed = await this.db.delete(epgPrograms).where(and(eq(epgPrograms.sourceId, this.provider.sourceId), or(lt(epgPrograms.endAt, minDate), gt(epgPrograms.startAt, maxDate)))).returning({ id: epgPrograms.id });
      await this.db.update(epgSyncRuns).set({ status: "success", finishedAt: new Date(), sourceTimestamp: parsed.sourceTimestamp, importedRows, deletedRows: removed.length+expired.length }).where(eq(epgSyncRuns.id, runId));
      await this.db.delete(epgSyncRuns).where(lt(epgSyncRuns.startedAt,new Date(now.getTime()-30*86_400_000)));
      return { sourceId: this.provider.sourceId, importedRows, deletedRows: removed.length+expired.length };
    } catch (error) {
      const code = syncErrorCode(error);
      await this.db.update(epgSyncRuns).set({ status: "failed", finishedAt: new Date(), errorCode: `${stage}:${code}` }).where(eq(epgSyncRuns.id, runId));
      throw new EpgSyncError(code, stage, snapshotBytes, programCount);
    }
  }

  async listWindow(start: Date, end: Date, country = "RO", userId="",options:{futureOnly?:boolean;channelId?:string;offset?:number;favoritesOnly?:boolean;singleBucket?:boolean;limit?:number}={}) {
    const favorite=sql<boolean>`exists(select 1 from channel_favorites f where f.channel_id=${channels.id} and f.user_id=${userId})`.mapWith(Boolean);
    const bucket=sql<number>`case when ${epgPrograms.startAt}<=${+start} then 0 when ${epgPrograms.startAt}<${+start+30*60_000} then 1 when ${epgPrograms.startAt}<${+start+60*60_000} then 2 else 3 end`;
    return this.db.select({
      favorite,
      id: epgPrograms.id, title: epgPrograms.title, subtitle: epgPrograms.subtitle, description: epgPrograms.description,
      startAt: epgPrograms.startAt, endAt: epgPrograms.endAt, category: epgPrograms.category,
      year: epgPrograms.year, matchedTmdbId: epgPrograms.matchedTmdbId, matchedMediaType: epgPrograms.matchedMediaType, matchConfidence: epgPrograms.matchConfidence,
      channel: { id: channels.id, name: channels.displayName, logoUrl: channels.logoUrl },
    }).from(epgPrograms).innerJoin(channels, eq(epgPrograms.channelId, channels.id))
      .where(and(eq(channels.country, country),eq(channels.active,true), lt(epgPrograms.startAt, end), gt(epgPrograms.endAt, start),options.futureOnly?gt(epgPrograms.startAt,start):undefined,options.channelId?eq(channels.id,options.channelId):undefined,options.favoritesOnly?favorite:undefined)).orderBy(options.singleBucket?sql`0+0`:bucket,desc(favorite),epgPrograms.startAt,channels.displayName,epgPrograms.id).limit(options.limit??100).offset(options.offset??0);
  }

  async listChannels(userId:string,country:string,search="",offset=0,favoritesOnly=false){
    const favorite=sql<boolean>`exists(select 1 from channel_favorites f where f.channel_id=${channels.id} and f.user_id=${userId})`.mapWith(Boolean);
    const available=sql<boolean>`${channels.active}=1 and exists(select 1 from epg_programs p where p.channel_id=${channels.id} and p.end_at>${Date.now()})`.mapWith(Boolean);
    return this.db.select({id:channels.id,name:channels.displayName,logoUrl:channels.logoUrl,favorite,available,active:channels.active}).from(channels).where(and(eq(channels.country,country),or(eq(channels.active,true),favorite),sql`instr(lower(${channels.displayName}),lower(${search}))>0`,favoritesOnly?favorite:undefined)).orderBy(desc(favorite),channels.displayName,channels.id).limit(50).offset(offset);
  }

  async setChannelFavorite(userId:string,country:string,channelId:string,favorite:boolean){
    await this.db.transaction(async tx=>{
      const channel=(await tx.select().from(channels).where(and(eq(channels.id,channelId),eq(channels.country,country))).limit(1))[0];
      if(!channel)throw new Error("CHANNEL_NOT_FOUND");
      if(!favorite){await tx.delete(channelFavorites).where(and(eq(channelFavorites.userId,userId),eq(channelFavorites.channelId,channelId)));return;}
      if(!channel.active)throw new Error("CHANNEL_NOT_FOUND");
      const own=await tx.select().from(channelFavorites).innerJoin(channels,eq(channels.id,channelFavorites.channelId)).where(and(eq(channelFavorites.userId,userId),eq(channels.country,country)));
      if(own.some(f=>f.channel_favorites.channelId===channelId))return;
      if(own.length>=50)throw new Error("CHANNEL_FAVORITE_LIMIT");
      const countryFavorites=await tx.selectDistinct({id:channelFavorites.channelId}).from(channelFavorites).innerJoin(channels,eq(channels.id,channelFavorites.channelId)).where(eq(channels.country,country));
      if(countryFavorites.length>=120&&!countryFavorites.some(f=>f.id===channelId))throw new Error("CHANNEL_FAVORITE_CAPACITY");
      await tx.insert(channelFavorites).values({userId,channelId}).onConflictDoNothing();
    });
  }

  async status(country: string) {
    return this.db.select().from(epgSyncRuns).where(eq(epgSyncRuns.sourceId, `iptv-org:${country}`)).orderBy(desc(epgSyncRuns.startedAt)).limit(1);
  }

  private async resolveMatch(program: NormalizedProgram): Promise<MatchResult | null> {
    const category = program.category?.toLowerCase() ?? "";
    const mediaType = /series|serial|episode/.test(category) ? "series" as const : /movie|film/.test(category) ? "movie" as const : null;
    if (!mediaType) return null;
    const normalizedTitle = `${this.provider.country ?? "RO"}:${normalizeEpgTitle(program.title)}:${program.year ?? "unknown"}`;
    const cached = (await this.db.select().from(epgTmdbMatches).where(and(eq(epgTmdbMatches.normalizedTitle, normalizedTitle), eq(epgTmdbMatches.mediaType, mediaType))).limit(1))[0];
    if (cached?.confidence && cached.confidence >= 0.72) return { mediaType: cached.mediaType, tmdbId: cached.tmdbId, confidence: cached.confidence, evidence: JSON.parse(cached.evidenceJson) as string[] };
    // Matching needs titles/year/overview, not streaming-provider hydration for
    // twenty search results. Avoid blocking the guide import on unrelated reads.
    const candidates = await this.catalog.search({ query: program.title, region: this.provider.country ?? "RO",summaryOnly:true });
    const match = bestEpgMatch(program, candidates.filter((candidate) => candidate.mediaType === mediaType));
    if (!match) return null;
    await this.db.insert(epgTmdbMatches).values({ normalizedTitle, mediaType: match.mediaType, tmdbId: match.tmdbId, confidence: match.confidence, evidenceJson: JSON.stringify(match.evidence) })
      .onConflictDoUpdate({ target: [epgTmdbMatches.normalizedTitle, epgTmdbMatches.mediaType], set: { tmdbId: match.tmdbId, confidence: match.confidence, evidenceJson: JSON.stringify(match.evidence), updatedAt: new Date() } });
    return match;
  }
}
