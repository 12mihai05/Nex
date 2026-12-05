import { randomUUID } from "node:crypto";
import { and, or, desc, eq, gt, lt, sql, inArray } from "drizzle-orm";
import type { NexDatabase } from "../db/client.js";
import { getDatabase } from "../db/client.js";
import {
  aiUsage, conversationDisplayedItems, conversationMessages, conversationSessions, epgPrograms, profiles, reminders,
  sessionContext, userEvents, userLanguagePreferences, userStreamingServices, userTastePreferences, userTitleFeedback,
  watchHistory, watchlist, channels, userTasteSummaries, tmdbCache, chatRequests,
} from "../db/schema.js";
import type { ContentItem, TasteSignal, ChatBlock } from "../domain/types.js";
import type {ChatActionPlan} from '../services/chat-action-types.js';
import { calculateReminderTime } from "../services/reminder.js";
import { aggregateEvidence, evidenceWeight, signalStrength, titleDimensions, titleReliability, type TasteEvidence } from "../services/taste.js";
import type { RankedContent } from "../domain/types.js";
import { RecommendationStore } from './recommendation-store.js';
import {cleanChatBlocks,cleanChatCopy} from '../domain/chat-copy.js';
import {createHash} from 'node:crypto';
import type {TasteEditPlan} from '../services/chat-taste-edit.js';
import {ConversationMemoryRepository} from './conversation-memory-repository.js';

export interface SettingsInput {
  country?: string | undefined;
  timezone?: string | undefined;
  appearance?: "system" | "light" | "dark" | undefined;
  behaviorPersonalization?: boolean | undefined;
  remindersEnabled?: boolean | undefined;
  onboardingComplete?: boolean | undefined;
  recommendationEngine?: import('../domain/types.js').RecommendationEngine | undefined;
}

export class UserRepository {
  conversationMemory(){return new ConversationMemoryRepository(this.db);}
  constructor(private readonly db: Pick<NexDatabase,"select"|"insert"|"update"|"delete"|"transaction"> = getDatabase()) {}
  recommendationStore() { return new RecommendationStore(this.db); }

  async ensureProfile(userId: string): Promise<void> {
    await this.db.insert(profiles).values({ userId }).onConflictDoNothing();
  }

  async getSettings(userId: string) {
    let profile = (await this.db.select().from(profiles).where(eq(profiles.userId, userId)).limit(1))[0];
    if(!profile){await this.ensureProfile(userId);profile=(await this.db.select().from(profiles).where(eq(profiles.userId,userId)).limit(1))[0]!;}
    const [services,languages] = await Promise.all([
      this.db.select().from(userStreamingServices).where(eq(userStreamingServices.userId, userId)),
      this.db.select().from(userLanguagePreferences).where(eq(userLanguagePreferences.userId, userId)),
    ]);
    return { profile, services, languages };
  }

  async updateSettings(userId: string, input: SettingsInput): Promise<void> {
    if(input.behaviorPersonalization===false) await this.recommendationStore().clearPrivate(userId);
    await this.ensureProfile(userId);
    await this.db.update(profiles).set({ ...input, updatedAt: new Date() }).where(eq(profiles.userId, userId));
    if (input.remindersEnabled === false) await this.db.update(reminders).set({active:false,updatedAt:new Date()}).where(eq(reminders.userId,userId));
  }

  async replaceServices(userId: string, services: Array<{ providerId: number; providerName: string; logoPath?: string | null | undefined }>): Promise<void> {
    await this.db.delete(userStreamingServices).where(eq(userStreamingServices.userId, userId));
    if (services.length) await this.db.insert(userStreamingServices).values(services.map((service) => ({ userId, providerId: service.providerId, providerName: service.providerName, logoPath: service.logoPath ?? null })));
  }

  async replaceLanguages(userId: string, audio: string[], subtitles: string[], preferOriginal: boolean): Promise<void> {
    await this.db.delete(userLanguagePreferences).where(eq(userLanguagePreferences.userId, userId));
    const rows = [
      ...audio.map((languageCode) => ({ userId, kind: "audio" as const, languageCode, preferOriginal })),
      ...subtitles.map((languageCode) => ({ userId, kind: "subtitle" as const, languageCode, preferOriginal: false })),
    ];
    if (rows.length) await this.db.insert(userLanguagePreferences).values(rows);
  }

  async getTaste(userId: string): Promise<TasteSignal[]> {
    return (await this.db.select().from(userTastePreferences).where(eq(userTastePreferences.userId, userId))).flatMap((row) => {
      const original = JSON.parse(row.evidenceJson) as TasteEvidence[];
      const entries = original.filter(e=>e.source!=="watchlist");
      if(!entries.length&&(original.length||row.source==="watchlist"))return [];
      return entries.length ? aggregateEvidence(row.dimension, row.key, entries) : { dimension: row.dimension, key: row.key, score: row.score, confidence: row.confidence, evidenceCount: row.evidenceCount, source: row.source, explicit: row.explicit, sources: [row.source], updatedAt: row.updatedAt.toISOString() };
    });
  }

  async upsertTaste(userId: string, signals: TasteSignal[], evidenceId?: string, evidenceGroup?:string): Promise<void> {
    await this.recommendationStore().clearPrivate(userId);
    for (const original of signals) {
      const signal = { ...original };
      let key = signal.key.trim().toLowerCase();
      if (["sci-fi","scifi"].includes(key)) key="science fiction";
      if (key === "musicals") key="musical";
      if (signal.dimension === "theme" || (signal.dimension === "genre" && key === "musical")) signal.dimension="keyword";
      const existing = (await this.db.select().from(userTastePreferences).where(and(eq(userTastePreferences.userId,userId),eq(userTastePreferences.dimension,signal.dimension),eq(userTastePreferences.key,key))).limit(1))[0];
      let entries: TasteEvidence[] = existing ? JSON.parse(existing.evidenceJson) as TasteEvidence[] : [];
      if (existing && !entries.length) entries = [{ id: "legacy", source: existing.source, score: existing.score, weight: Math.max(.1,existing.confidence), explicit: /explicit|onboarding/.test(existing.source), at: existing.updatedAt.toISOString() }];
      const id = evidenceId ?? signal.source;
      const priorMeaning=entries.filter(e=>e.meaning).at(-1)?.meaning;
      const priorExample=entries.filter(e=>e.example).at(-1)?.example;
      entries = entries.filter((e) => e.id !== id);
      const conditions=signal.conditions??(existing?JSON.parse(existing.evidenceJson) as TasteEvidence[]:[]).filter(e=>e.conditions?.length).at(-1)?.conditions;
      const meaning=signal.meaning??(signal.source==='explicit_edit'?priorMeaning:undefined);
      const example=signal.example??(signal.source==='explicit_edit'?priorExample:undefined);
      entries.push({ id, ...(evidenceGroup?{group:evidenceGroup}:{}), source: signal.source, score: signal.score, weight: evidenceWeight(signal.source)*signal.confidence, explicit: !["watchlist","search","detail_open"].includes(signal.source), at: new Date().toISOString(),...(typeof signal.exclude==='boolean'?{exclude:signal.exclude}:{}),...(conditions?.length?{conditions}:{}),...(signal.statement?{statement:signal.statement}:{}),...(meaning?{meaning}:{}),...(example?{example}:{}) });
      entries = entries.slice(-64);
      const merged = aggregateEvidence(signal.dimension,key,entries);
      const values = { dimension: signal.dimension, key, score: merged.score, confidence: merged.confidence, evidenceCount: merged.evidenceCount, source: merged.source, explicit: merged.explicit ?? false, evidenceJson: JSON.stringify(entries), lastEvidenceAt: new Date(), updatedAt: new Date() };
      await this.db.insert(userTastePreferences).values({ id: randomUUID(), userId, ...values }).onConflictDoUpdate({ target: [userTastePreferences.userId,userTastePreferences.dimension,userTastePreferences.key], set: values });
    }
  }

  async learnFromTitle(userId: string, item: ContentItem, source: keyof typeof signalStrength | "onboarding_favorite") {
    if (source === "watched" || source === "watchlist") return;
    if (["super_like","like","meh","dislike","onboarding_favorite"].includes(source)) {
      await this.removeReactionEvidence(userId,item.mediaType,item.id,true);
      if(source === "meh") return;
    }
    if (["watchlist","search","detail_open"].includes(source) && !(await this.getSettings(userId)).profile.behaviorPersonalization) return;
    const score = source === "onboarding_favorite" ? .8 : signalStrength[source];
    await this.upsertTaste(userId,titleDimensions(item).map((d)=>({ ...d, score, confidence: titleReliability[d.dimension] ?? .1, evidenceCount: 1, source })), `reaction:${item.mediaType}:${item.id}`,item.collection?`collection:${item.collection}`:undefined);
  }

  async clearTaste(userId: string): Promise<void> {
    await this.db.delete(userTasteSummaries).where(eq(userTasteSummaries.userId,userId));
    await this.recommendationStore().clearPrivate(userId);
    await this.db.delete(userTastePreferences).where(eq(userTastePreferences.userId, userId));
  }

  async removeTaste(userId:string,dimension:string,key:string):Promise<void>{
    await this.recommendationStore().clearPrivate(userId);
    await this.db.delete(userTastePreferences).where(and(eq(userTastePreferences.userId,userId),eq(userTastePreferences.dimension,dimension),eq(userTastePreferences.key,key)));
  }

  async listWatchlist(userId: string) {
    return this.db.select().from(watchlist).where(eq(watchlist.userId, userId)).orderBy(desc(watchlist.createdAt));
  }

  async addWatchlist(userId: string, item: Pick<ContentItem, "id" | "mediaType" | "title" | "posterUrl"> & Partial<ContentItem>): Promise<void> {
    const traitsJson=JSON.stringify([...(item.genres??[]).map(key=>({dimension:"genre",key:key.toLowerCase()})),...(item.keywords??[]).slice(0,12).map(key=>({dimension:"keyword",key:key.toLowerCase()}))]);
    await this.db.insert(watchlist).values({ userId, tmdbId: item.id, mediaType: item.mediaType, titleSnapshot: item.title, posterPath: item.posterUrl,traitsJson }).onConflictDoUpdate({target:[watchlist.userId,watchlist.mediaType,watchlist.tmdbId],set:{traitsJson,titleSnapshot:item.title,posterPath:item.posterUrl}});
    await this.addEvent(userId, "watchlist_add", item.mediaType, item.id, 0.42);
  }

  async removeWatchlist(userId: string, mediaType: "movie" | "series", tmdbId: number): Promise<void> {
    await this.db.delete(watchlist).where(and(eq(watchlist.userId, userId), eq(watchlist.mediaType, mediaType), eq(watchlist.tmdbId, tmdbId)));
  }

  async listHistory(userId: string) {
    // Legacy Seen entries predate saved artwork. Reuse an indexed catalog
    // snapshot in the same query rather than making a title request per card.
    const rows = await this.db.select({entry:watchHistory,cached:tmdbCache.payloadJson})
      .from(watchHistory).leftJoin(profiles,eq(profiles.userId,watchHistory.userId))
      .leftJoin(tmdbCache,eq(tmdbCache.cacheKey,sql`'title:' || ${watchHistory.mediaType} || ':' || ${watchHistory.tmdbId} || ':' || coalesce(${profiles.country}, 'RO')`))
      .where(eq(watchHistory.userId,userId)).orderBy(desc(watchHistory.watchedAt));
    return rows.map(({entry,cached})=>{
      if(entry.posterPath||!cached)return entry;
      try {const item=JSON.parse(cached);return {...entry,posterPath:typeof item.posterUrl==='string'?item.posterUrl:null};}
      catch{return entry;}
    });
  }

  async removeWatched(userId: string, mediaType: "movie" | "series", tmdbId: number): Promise<void> {
    await this.db.delete(watchHistory).where(and(eq(watchHistory.userId,userId),eq(watchHistory.mediaType,mediaType),eq(watchHistory.tmdbId,tmdbId)));
  }

  async listFeedback(userId: string) {
    return this.db.select().from(userTitleFeedback).where(eq(userTitleFeedback.userId,userId));
  }

  private async removeReactionEvidence(userId: string, mediaType: string, tmdbId: number, includeWatchlist=false) {
    await this.recommendationStore().clearPrivate(userId);
    const evidenceId=`reaction:${mediaType}:${tmdbId}`;
    const rows=await this.db.select().from(userTastePreferences).where(eq(userTastePreferences.userId,userId));
    for(const row of rows){
      const old=JSON.parse(row.evidenceJson) as TasteEvidence[];
      const entries=old.filter(e=>e.id!==evidenceId&&(!includeWatchlist||e.id!==`watchlist:${mediaType}:${tmdbId}`));
      if(entries.length===old.length)continue;
      if(!entries.length){await this.db.delete(userTastePreferences).where(and(eq(userTastePreferences.userId,userId),eq(userTastePreferences.id,row.id)));continue;}
      const merged=aggregateEvidence(row.dimension,row.key,entries);
      await this.db.update(userTastePreferences).set({score:merged.score,confidence:merged.confidence,evidenceCount:merged.evidenceCount,source:merged.source,explicit:merged.explicit??false,evidenceJson:JSON.stringify(entries),updatedAt:new Date()}).where(and(eq(userTastePreferences.userId,userId),eq(userTastePreferences.id,row.id)));
    }
  }

  async clearFeedback(userId: string, mediaType: "movie" | "series", tmdbId: number) {
    await this.db.transaction(async tx=>{
      await tx.delete(userTitleFeedback).where(and(eq(userTitleFeedback.userId,userId),eq(userTitleFeedback.mediaType,mediaType),eq(userTitleFeedback.tmdbId,tmdbId)));
      await new UserRepository(tx).removeReactionEvidence(userId,mediaType,tmdbId);
    });
  }

  async applyFeedback(userId: string,item: ContentItem,reaction:"like"|"super_like"|"meh"|"dislike") {
    await this.db.transaction(async tx=>{
      const scoped=new UserRepository(tx);
      await scoped.setFeedback(userId,item.mediaType,item.id,reaction);
      await scoped.learnFromTitle(userId,item,reaction);
    });
  }

  async markWatched(userId: string, item: Pick<ContentItem, "id" | "mediaType" | "title"> & Partial<ContentItem>, watchedAt = new Date()): Promise<void> {
    const traits=[...(item.genres??[]).map(key=>({dimension:"genre",key:key.toLowerCase()})),...(item.keywords??[]).slice(0,12).map(key=>({dimension:"keyword",key:key.toLowerCase()}))];
    const traitsJson=JSON.stringify(traits);
    await this.db.insert(watchHistory).values({ id: randomUUID(), userId, mediaType: item.mediaType, tmdbId: item.id, titleSnapshot: item.title, posterPath:item.posterUrl, traitsJson, watchedAt })
      .onConflictDoUpdate({ target: [watchHistory.userId, watchHistory.mediaType, watchHistory.tmdbId], set: { watchedAt, titleSnapshot: item.title,posterPath:item.posterUrl,traitsJson } });
    await this.addEvent(userId, "watched", item.mediaType, item.id, 0);
  }

  async setFeedback(userId: string, mediaType: "movie" | "series", tmdbId: number, reaction: "super_like" | "like" | "meh" | "dislike"): Promise<void> {
    await this.db.insert(userTitleFeedback).values({ userId, mediaType, tmdbId, reaction }).onConflictDoUpdate({ target: [userTitleFeedback.userId, userTitleFeedback.mediaType, userTitleFeedback.tmdbId], set: { reaction, updatedAt: new Date() } });
    const strength = signalStrength[reaction];
    await this.addEvent(userId, reaction, mediaType, tmdbId, strength);
  }

  async getRecommendationState(userId: string) {
    const [settings, taste, history, saved, feedback, events] = await Promise.all([this.getSettings(userId), this.getTaste(userId), this.listHistory(userId), this.listWatchlist(userId), this.db.select().from(userTitleFeedback).where(eq(userTitleFeedback.userId,userId)), this.db.select().from(userEvents).where(and(eq(userEvents.userId,userId),gt(userEvents.createdAt,new Date(Date.now()-30*86_400_000)))).orderBy(desc(userEvents.createdAt)).limit(500)]);
    const rated=new Set(feedback.map(r=>`${r.mediaType}:${r.tmdbId}`));
    return {
      country: settings.profile.country,
      ...(settings.profile.recommendationEngine!=='baseline'?{recommendationEngine:settings.profile.recommendationEngine as import('../domain/types.js').RecommendationEngine}:{}),
      timezone: settings.profile.timezone,
      ownedProviderIds: settings.services.map((row) => row.providerId), taste,
      watchedIds: new Set(history.map((row) => row.tmdbId)), watchlistIds: new Set(saved.map((row) => row.tmdbId)),
      watchedKeys: new Set(history.map((r)=>`${r.mediaType}:${r.tmdbId}`)), watchlistKeys: new Set(saved.map((r)=>`${r.mediaType}:${r.tmdbId}`)),
      ratedKeys: new Set(feedback.map(r=>`${r.mediaType}:${r.tmdbId}`)),
      wantHints: settings.profile.behaviorPersonalization ? saved.filter(h=>!rated.has(`${h.mediaType}:${h.tmdbId}`)).flatMap(h=>JSON.parse(h.traitsJson) as Array<{dimension:string;key:string}>) : [],
      behaviorPersonalization: settings.profile.behaviorPersonalization,
      // Kept separate from durable declared taste: history is not an explicit Like.
      seenHints: settings.profile.behaviorPersonalization ? history.filter(h=>!feedback.some(f=>f.mediaType===h.mediaType&&f.tmdbId===h.tmdbId)).flatMap(h=>JSON.parse(h.traitsJson) as Array<{dimension:string;key:string}>) : [],
      rejectedKeys: new Set([...feedback.filter((r)=>r.reaction === "dislike").map((r)=>`${r.mediaType}:${r.tmdbId}`), ...events.filter((r)=>r.eventType === "rejected" && +r.createdAt > Date.now()-7*86_400_000).map((r)=>`${r.mediaType}:${r.tmdbId}`)]),
      recentlyShown: new Map(events.filter((r)=>r.eventType === "shown").reverse().map((r)=>[`${r.mediaType}:${r.tmdbId}`, +r.createdAt])),
      favorites: feedback.filter((r)=>r.reaction === "super_like" || r.reaction === "like"), saved,
    };
  }

  async recordRecommendations(userId: string, ranked: RankedContent[], context: string): Promise<void> {
    if (ranked.length) await this.db.insert(userEvents).values(ranked.map((r,index)=>({ id: randomUUID(), userId, eventType: "shown", mediaType: r.item.mediaType, tmdbId: r.item.id, strength: 0, metadataJson: JSON.stringify({ context, rank: index+1, evidence: r.evidence, score: r.score }) })));
  }

  async recommendationEvidence(userId:string,mediaType:string,tmdbId:number,context:string){
    if(!await this.assertConversation(userId,context))throw new Error('CONVERSATION_NOT_FOUND');
    const rows=await this.db.select({metadata:userEvents.metadataJson}).from(userEvents).where(and(eq(userEvents.userId,userId),eq(userEvents.eventType,'shown'),eq(userEvents.mediaType,mediaType),eq(userEvents.tmdbId,tmdbId))).orderBy(desc(userEvents.createdAt)).limit(20);
    const data=rows.map(r=>{try{return JSON.parse(r.metadata??'{}') as {context?:string;evidence?:import('../domain/types.js').RecommendationEvidence[]};}catch{return {};}});
    return (data.find(r=>r.context===context)??data[0])?.evidence??null;
  }

  async tasteSnapshot(userId:string){
    const rows=await this.db.select().from(userTastePreferences).where(eq(userTastePreferences.userId,userId)).orderBy(userTastePreferences.id);
    return createHash('sha256').update(JSON.stringify(rows)).digest('hex');
  }

  async commitTasteEdit(userId:string,sessionId:string,id:string,cancel=false):Promise<ChatBlock[]>{
    return this.db.transaction(async tx=>{
      const repo=new UserRepository(tx),context=await repo.getSessionContext(userId,sessionId);
      const receipt=context.tasteEditReceipt as {id:string;blocks:ChatBlock[]}|undefined;
      if(receipt?.id===id)return receipt.blocks;
      const plan=context.tasteEditPlan as TasteEditPlan|undefined;
      if(!plan||plan.id!==id||plan.expiresAt<Date.now())throw new Error('TASTE_EDIT_EXPIRED');
      const blocks:ChatBlock[]=cancel?[{type:'text',content:'Cancelled. Your Taste has not changed.'}]:[{type:'confirmation',content:'Your Taste correction is saved. Your library and ratings are unchanged. Refresh Home to get new recommendations.'}];
      if(!cancel){
        if(await repo.tasteSnapshot(userId)!==plan.snapshot)throw new Error('TASTE_EDIT_STALE');
        await repo.recommendationStore().clearPrivate(userId);
        if(plan.targets.length)await tx.delete(userTastePreferences).where(and(eq(userTastePreferences.userId,userId),or(...plan.targets.map(target=>and(eq(userTastePreferences.dimension,target.dimension),eq(userTastePreferences.key,target.key))))));
        if(plan.replacements.length)await repo.upsertTaste(userId,plan.replacements,'chat_edit:'+id);
      }
      await repo.setSessionContext(userId,sessionId,{...context,tasteEditPlan:undefined,tasteEditReceipt:{id,blocks}});return blocks;
    });
  }

  async sessionRecommendationKeys(userId:string,conversationSessionId:string):Promise<Set<string>>{
    if(!await this.assertConversation(userId,conversationSessionId))throw new Error('CONVERSATION_NOT_FOUND');
    const rows=await this.db.select({mediaType:userEvents.mediaType,tmdbId:userEvents.tmdbId}).from(userEvents)
      .where(and(eq(userEvents.userId,userId),eq(userEvents.eventType,'shown'),sql`json_extract(${userEvents.metadataJson}, '$.context') = ${conversationSessionId}`));
    return new Set(rows.filter(r=>r.tmdbId!==null).map(r=>`${r.mediaType}:${r.tmdbId}`));
  }

  async rejectTitle(userId: string, mediaType: string, tmdbId: number) { await this.addEvent(userId,"rejected",mediaType,tmdbId,0); }

  async getSessionContext(userId: string, conversationSessionId: string) {
    if (!await this.assertConversation(userId,conversationSessionId)) throw new Error("CONVERSATION_NOT_FOUND");
    const row = (await this.db.select().from(sessionContext).where(and(eq(sessionContext.userId,userId),eq(sessionContext.conversationSessionId,conversationSessionId))).limit(1))[0];
    if(!row)return {};
    const value=JSON.parse(row.contextJson) as Record<string,unknown>;
    // Canonical conversation memory survives reopening. Proposals, schedule
    // snapshots and temporary legacy context still expire independently.
    return row.expiresAt>new Date()?value:value.assistantMemory?{assistantMemory:value.assistantMemory}:{};
  }

  async commitChatPlan(userId:string,sessionId:string,planId:string|undefined,cancel=false):Promise<ChatBlock[]>{
    return this.db.transaction(async tx=>{
      const repo=new UserRepository(tx);
      const context=await repo.getSessionContext(userId,sessionId);
      const receipt=context.chatReceipt as {id:string;blocks:ChatBlock[]}|undefined;
      if(planId&&receipt?.id===planId){
        for(const block of receipt.blocks){
          if(block.type==='confirmation'&&block.action?.type==='setReminder'){
            const action=block.action;
            const existing=(await repo.listReminders(userId)).find(r=>r.id===action.id);
            if(!existing||!existing.active||existing.title!==action.title||existing.channelName!==action.channelName||existing.offsetMinutes!==action.offsetMinutes||existing.startsAt.toISOString()!==action.startsAt||+existing.notifyAt<=Date.now())throw new Error('REMINDER_RECEIPT_STALE');
          }
        }
        return receipt.blocks;
      }
      const plan=context.chatPlan as ChatActionPlan|undefined;
      if(!plan||plan.expiresAt<Date.now()||(planId&&plan.id!==planId))throw new Error('CHAT_PLAN_EXPIRED');
      if(cancel){delete context.chatPlan;await repo.setSessionContext(userId,sessionId,context);return [{type:'text',content:'Cancelled. Nothing changed.'}];}
      const blocks:ChatBlock[]=[];
      if(plan.reminder){
        const expected=plan.reminder;
        const current=(await tx.select({startAt:epgPrograms.startAt,title:epgPrograms.title,channelName:channels.displayName,country:channels.country,active:channels.active})
          .from(epgPrograms).innerJoin(channels,eq(channels.id,epgPrograms.channelId)).where(eq(epgPrograms.id,expected.id)).limit(1))[0];
        if(!current||!current.active||current.country!==plan.country||current.startAt.toISOString()!==expected.startAt||current.title!==expected.title||current.channelName!==expected.channelName)throw new Error('EPG_CHANGED');
        const r=await repo.createReminder(userId,expected.id,expected.offsetMinutes);
        blocks.push({type:'confirmation',content:`Reminder saved for ${r.title} on ${r.channelName}; your device must confirm notification scheduling.`,
          action:{type:'setReminder',id:r.id,epgProgramId:r.epgProgramId,title:r.title,channelName:r.channelName,country:current.country,startsAt:r.startsAt.toISOString(),offsetMinutes:r.offsetMinutes}});
      }else{
        if(!plan.entries.length||plan.entries.length>50)throw new Error('INVALID_CHAT_PLAN');
        // Each operation and its taste evidence are committed with the receipt.
        // Cache taste rows once for the entire list, not once per title/trait.
        const opinions=plan.entries.filter(e=>e.change.rating!=='keep');
        const tasteRows=opinions.length?await tx.select().from(userTastePreferences).where(eq(userTastePreferences.userId,userId)):[];
        const taste=new Map<string,{dimension:string;key:string;entries:TasteEvidence[];row?:typeof userTastePreferences.$inferSelect}>(tasteRows.map(r=>[`${r.dimension}:${r.key}`,{dimension:r.dimension,key:r.key,entries:JSON.parse(r.evidenceJson) as TasteEvidence[],row:r}]));
        const touched=new Set<string>();const now=new Date();
        for(const {item,change} of plan.entries){
          if(change.watchlist==='add')await repo.addWatchlist(userId,item);
          if(change.watchlist==='remove')await repo.removeWatchlist(userId,item.mediaType,item.id);
          if(change.seen==='seen')await repo.markWatched(userId,item);
          if(change.seen==='unseen')await repo.removeWatched(userId,item.mediaType,item.id);
          if(change.rating==='keep')continue;
          if(change.rating==='clear')await tx.delete(userTitleFeedback).where(and(eq(userTitleFeedback.userId,userId),eq(userTitleFeedback.mediaType,item.mediaType),eq(userTitleFeedback.tmdbId,item.id)));
          else await repo.setFeedback(userId,item.mediaType,item.id,change.rating);
          const evidenceId=`reaction:${item.mediaType}:${item.id}`;
          for(const [key,value] of taste){const filtered=value.entries.filter(e=>e.id!==evidenceId&&e.id!==`watchlist:${item.mediaType}:${item.id}`);
            if(filtered.length!==value.entries.length){value.entries=filtered;touched.add(key);}}
          if(change.rating==='clear'||change.rating==='meh')continue;
          for(const d of titleDimensions(item)){
            let key=d.key.trim().toLowerCase();let dimension=d.dimension;
            if(['sci-fi','scifi'].includes(key))key='science fiction';if(key==='musicals')key='musical';
            if(dimension==='theme'||dimension==='genre'&&key==='musical')dimension='keyword';
            const mapKey=`${dimension}:${key}`;let value=taste.get(mapKey);
            if(!value){value={dimension,key,entries:[]};taste.set(mapKey,value);}
            if(value.row&&!value.entries.length&&!touched.has(mapKey))value.entries=[{id:'legacy',source:value.row.source,score:value.row.score,weight:Math.max(.1,value.row.confidence),explicit:/explicit|onboarding/.test(value.row.source),at:value.row.updatedAt.toISOString()}];
            value.entries=value.entries.filter(e=>e.id!==evidenceId);
            value.entries.push({id:evidenceId,...(item.collection?{group:`collection:${item.collection}`} : {}),source:change.rating,score:signalStrength[change.rating],weight:evidenceWeight(change.rating)*(titleReliability[dimension]??.1),explicit:true,at:now.toISOString()});
            value.entries=value.entries.slice(-64);touched.add(mapKey);
          }
        }
        const upserts=[];
        for(const key of touched){const value=taste.get(key)!;
          if(!value.entries.length){await tx.delete(userTastePreferences).where(and(eq(userTastePreferences.userId,userId),eq(userTastePreferences.dimension,value.dimension),eq(userTastePreferences.key,value.key)));continue;}
          const merged=aggregateEvidence(value.dimension,value.key,value.entries);
          upserts.push({id:randomUUID(),userId,dimension:value.dimension,key:value.key,score:merged.score,confidence:merged.confidence,evidenceCount:merged.evidenceCount,source:merged.source,explicit:merged.explicit??false,evidenceJson:JSON.stringify(value.entries),lastEvidenceAt:now,updatedAt:now});
        }
        for(let i=0;i<upserts.length;i+=20)await tx.insert(userTastePreferences).values(upserts.slice(i,i+20)).onConflictDoUpdate({target:[userTastePreferences.userId,userTastePreferences.dimension,userTastePreferences.key],set:{score:sql`excluded.score`,confidence:sql`excluded.confidence`,evidenceCount:sql`excluded.evidence_count`,source:sql`excluded.source`,explicit:sql`excluded.explicit`,evidenceJson:sql`excluded.evidence_json`,lastEvidenceAt:now,updatedAt:now}});
        blocks.push({type:'confirmation',content:`Saved ${plan.entries.length} of ${plan.entries.length} titles.\n${plan.summary}\nAll other flags and ratings were left unchanged.`});
        blocks.push({type:'library_changes',status:'saved',items:plan.entries.map(({item,change})=>({id:item.id,mediaType:item.mediaType,title:item.title,year:item.year,posterUrl:item.posterUrl,
          changes:[change.watchlist==='add'?'Added to Want to see':change.watchlist==='remove'?'Removed from Want to see':null,change.seen==='seen'?'Marked Seen':change.seen==='unseen'?'Seen mark removed':null,change.rating==='keep'?null:change.rating==='clear'?'Rating cleared':`Rated ${change.rating.replace('_',' ')}`].filter((s):s is string=>s!==null)}))});
      }
      delete context.chatPlan;
      context.chatReceipt={id:plan.id,blocks};
      await repo.setSessionContext(userId,sessionId,context);
      return blocks;
    });
  }

  async createReminder(userId: string, epgProgramId: string, offsetMinutes: number) {
    if (!(await this.getSettings(userId)).profile.remindersEnabled) throw new Error("REMINDERS_DISABLED");
    const program = (await this.db.select().from(epgPrograms).where(eq(epgPrograms.id, epgProgramId)).limit(1))[0];
    if (!program) throw new Error("EPG_PROGRAM_NOT_FOUND");
    const notifyAt = calculateReminderTime(program.startAt, offsetMinutes);
    if (notifyAt <= new Date()) throw new Error("REMINDER_TIME_PASSED");
    const id = randomUUID();
    await this.db.insert(reminders).values({ id, userId, epgProgramId, offsetMinutes, notifyAt }).onConflictDoUpdate({ target: [reminders.userId, reminders.epgProgramId], set: { offsetMinutes, notifyAt, active: true, updatedAt: new Date() } });
    const saved = (await this.db.select().from(reminders).where(and(eq(reminders.userId,userId),eq(reminders.epgProgramId,epgProgramId))).limit(1))[0]!;
    const channel=(await this.db.select().from(channels).where(eq(channels.id,program.channelId)).limit(1))[0];
    return { id: saved.id, epgProgramId, title: program.title, channelName:channel?.displayName??null, startsAt: program.startAt, notifyAt, offsetMinutes };
  }

  async listReminders(userId: string) {
    return this.db.select({ id: reminders.id, epgProgramId: reminders.epgProgramId, notifyAt: reminders.notifyAt, offsetMinutes: reminders.offsetMinutes, active: reminders.active, title: epgPrograms.title, channelName:channels.displayName, startsAt: epgPrograms.startAt })
      .from(reminders).innerJoin(epgPrograms, eq(reminders.epgProgramId, epgPrograms.id)).leftJoin(channels,eq(channels.id,epgPrograms.channelId)).where(eq(reminders.userId, userId)).orderBy(reminders.notifyAt);
  }

  async deleteReminder(userId: string, id: string): Promise<boolean> {
    const deleted = await this.db.delete(reminders).where(and(eq(reminders.userId, userId), eq(reminders.id, id))).returning({ id: reminders.id });
    return deleted.length > 0;
  }

  async createConversation(userId: string): Promise<string> {
    const id = randomUUID();
    await this.db.insert(conversationSessions).values({ id, userId });
    return id;
  }

  async latestConversation(userId:string):Promise<string|undefined>{
    return (await this.db.select({id:conversationSessions.id}).from(conversationSessions).where(eq(conversationSessions.userId,userId)).orderBy(desc(conversationSessions.updatedAt),desc(conversationSessions.id)).limit(1))[0]?.id;
  }

  async conversationHistory(userId:string,before?:number){
    const cursor=sql<number>`conversation_messages.rowid`.mapWith(Number);
    const rows=await this.db.select({id:conversationMessages.id,cursor,role:conversationMessages.role,content:conversationMessages.content,blocksJson:conversationMessages.blocksJson})
      .from(conversationMessages).innerJoin(conversationSessions,eq(conversationSessions.id,conversationMessages.sessionId))
      .where(and(eq(conversationSessions.userId,userId),before===undefined?undefined:lt(cursor,before)))
      .orderBy(desc(cursor)).limit(31);
    const page=rows.slice(0,30);
    return {sessionId:await this.latestConversation(userId)??null,messages:page.reverse().map(({blocksJson,...r})=>({...r,blocks:blocksJson?JSON.parse(blocksJson):[]})),before:page[0]?.cursor??null,hasMore:rows.length>30};
  }

  async clearConversations(userId:string):Promise<void>{
    // Foreign-key cascades remove messages, displayed references and temporary
    // context/proposals. Explicitly saved library/taste/reminders are independent.
    await this.db.transaction(async tx=>{
      const active=await tx.select({id:chatRequests.requestId}).from(chatRequests).where(and(eq(chatRequests.userId,userId),eq(chatRequests.status,'running'),sql`${chatRequests.updatedAt} >= ${Date.now()-600_000}`)).limit(1);
      if(active.length)throw new Error('CHAT_BUSY');
      await tx.delete(userEvents).where(and(eq(userEvents.userId,userId),eq(userEvents.eventType,'shown'),
        inArray(sql<string>`json_extract(${userEvents.metadataJson}, '$.context')`,tx.select({id:conversationSessions.id}).from(conversationSessions).where(eq(conversationSessions.userId,userId)))));
      await tx.delete(conversationSessions).where(eq(conversationSessions.userId,userId));
      await tx.delete(chatRequests).where(eq(chatRequests.userId,userId));
    });
  }

  async assertConversation(userId: string, sessionId: string): Promise<boolean> {
    const row = await this.db.select({ id: conversationSessions.id }).from(conversationSessions).where(and(eq(conversationSessions.id, sessionId), eq(conversationSessions.userId, userId))).limit(1);
    return row.length === 1;
  }

  async addConversationMessage(userId: string, sessionId: string, role: "user" | "assistant", content: string, blocks?: unknown): Promise<string> {
    if (!await this.assertConversation(userId, sessionId)) throw new Error("CONVERSATION_NOT_FOUND");
    const id = randomUUID();
    const savedBlocks=role==='assistant'&&Array.isArray(blocks)?cleanChatBlocks(blocks as ChatBlock[]):blocks;
    await this.db.insert(conversationMessages).values({ id, sessionId, role, content:role==='assistant'?cleanChatCopy(content):content, blocksJson: savedBlocks ? JSON.stringify(savedBlocks) : null });
    await this.db.update(conversationSessions).set({ updatedAt: new Date() }).where(and(eq(conversationSessions.id, sessionId), eq(conversationSessions.userId, userId)));
    return id;
  }

  async recentConversationMessages(userId:string,sessionId:string,limit=8) {
    if(!await this.assertConversation(userId,sessionId))throw new Error('CONVERSATION_NOT_FOUND');
    const rows=await this.db.select({role:conversationMessages.role,content:conversationMessages.content})
      .from(conversationMessages).where(eq(conversationMessages.sessionId,sessionId))
      .orderBy(desc(conversationMessages.createdAt),sql`conversation_messages.rowid desc`).limit(Math.max(1,Math.min(24,limit)));
    return rows.reverse().map(r=>({...r,content:r.content.slice(0,2000)}));
  }

  async saveDisplayedItems(userId: string, sessionId: string, messageId: string, items: ContentItem[]): Promise<void> {
    if (!await this.assertConversation(userId, sessionId)) throw new Error("CONVERSATION_NOT_FOUND");
    await this.saveDisplayedReferences(userId,sessionId,messageId,items.map(item=>({contentType:item.mediaType,externalId:String(item.id),metadata:{title:item.title,originalTitle:item.originalTitle,year:item.year,source:'tmdb',tmdbId:item.id,entityType:item.mediaType}})));
  }

  async saveDisplayedReferences(userId: string, sessionId: string, messageId: string, items: Array<{ contentType: "movie" | "series" | "episode" | "liveEvent"; externalId: string; metadata?: Record<string, unknown> }>): Promise<void> {
    if (!await this.assertConversation(userId, sessionId)) throw new Error("CONVERSATION_NOT_FOUND");
    if (items.length) await this.db.insert(conversationDisplayedItems).values(items.map((item, index) => ({ id: randomUUID(), sessionId, messageId, position: index + 1, contentType: item.contentType, externalId: item.externalId, metadataJson: item.metadata ? JSON.stringify(item.metadata) : null })));
    if(items.length){const context=await this.getSessionContext(userId,sessionId);await this.setSessionContext(userId,sessionId,{...context,focus:undefined,displayedMessageId:messageId});}
  }

  async recentDisplayedItems(userId: string, sessionId: string) {
    if (!await this.assertConversation(userId, sessionId)) throw new Error("CONVERSATION_NOT_FOUND");
    const context=await this.getSessionContext(userId,sessionId);
    if(typeof context.displayedMessageId==='string')return this.db.select().from(conversationDisplayedItems).where(and(eq(conversationDisplayedItems.sessionId,sessionId),eq(conversationDisplayedItems.messageId,context.displayedMessageId))).orderBy(conversationDisplayedItems.position).limit(50);
    const rows = await this.db.select().from(conversationDisplayedItems).where(and(eq(conversationDisplayedItems.sessionId, sessionId),gt(conversationDisplayedItems.createdAt,new Date(Date.now()-12*3600000)))).orderBy(desc(conversationDisplayedItems.createdAt)).limit(50);
    const latestMessage = rows[0]?.messageId;
    return rows.filter((row) => row.messageId === latestMessage).sort((a, b) => a.position - b.position);
  }

  async setSessionContext(userId: string, conversationSessionId: string, value: Record<string, unknown>, ttlHours = 12): Promise<void> {
    if (!await this.assertConversation(userId, conversationSessionId)) throw new Error("CONVERSATION_NOT_FOUND");
    await this.db.insert(sessionContext).values({ conversationSessionId, userId, contextJson: JSON.stringify(value), expiresAt: new Date(Date.now() + ttlHours * 3_600_000) })
      .onConflictDoUpdate({ target: sessionContext.conversationSessionId, set: { contextJson: JSON.stringify(value), expiresAt: new Date(Date.now() + ttlHours * 3_600_000), updatedAt: new Date() } });
  }

  async incrementAiUsage(userId: string, dailyLimit: number, now = new Date(), purpose = 'chat'): Promise<boolean> {
    const date = now.toISOString().slice(0, 10)+(purpose==='chat'?'':`:${purpose}`);
    await this.db.insert(aiUsage).values({ userId, usageDate: date, messageCount: 0 }).onConflictDoNothing();
    const changed = await this.db.update(aiUsage).set({ messageCount: sql`${aiUsage.messageCount} + 1`, updatedAt: now }).where(and(eq(aiUsage.userId,userId),eq(aiUsage.usageDate,date),lt(aiUsage.messageCount,dailyLimit))).returning({ count: aiUsage.messageCount });
    return changed.length === 1;
  }

  async idsInWatchlist(userId: string, ids: number[]): Promise<Set<number>> {
    if (!ids.length) return new Set();
    const rows = await this.db.select({ id: watchlist.tmdbId }).from(watchlist).where(and(eq(watchlist.userId, userId), inArray(watchlist.tmdbId, ids)));
    return new Set(rows.map((row) => row.id));
  }

  private async addEvent(userId: string, eventType: string, mediaType: string, tmdbId: number, strength: number): Promise<void> {
    await this.db.insert(userEvents).values({ id: randomUUID(), userId, eventType, mediaType, tmdbId, strength });
  }
}
