import {and,eq,sql,desc,isNull,inArray} from 'drizzle-orm';
import {randomUUID} from 'node:crypto';
import {getDatabase,type NexDatabase} from '../db/client.js';
import {releaseSettings,releaseSubscriptions as subscriptions,releaseNotifications as notifications,profiles} from '../db/schema.js';
import {calendarDay,type Release,type ReleaseInfo} from '../domain/releases.js';
import type {TmdbRepository} from '../repositories/tmdb-repository.js';
import type {MediaType} from '../domain/types.js';

export function eligibleReleases(info:ReleaseInfo,kind:string,baseline:string[],today:string):Release[] {
  return info.releases.filter(r=>r.alertEligible!==false&&r.kind===kind&&r.date&&r.date<=today&&isRecent(r.date,today)&&!baseline.includes(r.key));
}

function isRecent(date:string,today:string) {
  return Date.parse(today)-Date.parse(date)<=7*86400000;
}

type Subscription = typeof subscriptions.$inferSelect;
const eventKeys = (json:string) => JSON.parse(json) as string[];
const identity = [subscriptions.userId,subscriptions.mediaType,subscriptions.tmdbId,subscriptions.kind,subscriptions.country];

function pendingCinemaReturn(dates:Release[],settled:Set<string>,today:string) {
  // A dated conflict can clear before the delivery window ends. Unknown
  // ineligible listings have no such window and cannot keep an alert alive.
  return dates.some(r=>r.kind==='cinema'&&!settled.has(r.key)&&(
    r.date===null?r.alertEligible!==false:isRecent(r.date,today)
  ));
}

export function movieAlerts(info:ReleaseInfo|undefined,rows:Subscription[],today:string) {
  return (['cinema','digital'] as const).map(kind=>{
    const subscription=rows.find(s=>s.kind===kind);
    const delivered=eventKeys(subscription?.deliveredJson??'[]');
    const dates=info?.releases.filter(r=>r.kind===kind)??[];
    const upcoming=(kind!=='digital'||!delivered.length)&&dates.some(r=>!delivered.includes(r.key)&&r.alertEligible!==false&&(r.date===null||r.date>today));
    const settled=new Set([...eventKeys(subscription?.baselineJson??'[]'),...delivered]);
    const completed=subscription?.fulfilled||(!upcoming&&delivered.length>0&&(
      kind==='digital'||!pendingCinemaReturn(dates,settled,today)
    ));
    const enabled=Boolean(subscription?.enabled&&!completed);
    return {kind,enabled,actionable:upcoming||enabled,allowUnknown:!dates.length&&!delivered.length};
  });
}

export class ReleaseTracking {
  constructor(private catalog:TmdbRepository,private db:NexDatabase=getDatabase()){}
  async list(userId:string){return this.db.select().from(subscriptions).where(eq(subscriptions.userId,userId));}
  async listForTitle(userId:string,mediaType:MediaType,tmdbId:number,country:string){
    return this.db.select().from(subscriptions).where(and(eq(subscriptions.userId,userId),
      eq(subscriptions.mediaType,mediaType),eq(subscriptions.tmdbId,tmdbId),eq(subscriptions.country,country)));
  }
  async settings(userId:string){return (await this.db.select().from(releaseSettings).where(eq(releaseSettings.userId,userId)))[0]??{followSeenSeries:false};}
  async setAuto(userId:string,enabled:boolean){
    await this.db.insert(releaseSettings).values({userId,followSeenSeries:enabled}).onConflictDoUpdate({target:releaseSettings.userId,set:{followSeenSeries:enabled}});
  }
  async follow(userId:string,mediaType:MediaType,tmdbId:number,kind:'cinema'|'digital'|'season',country:string,enabled:boolean,now=new Date()){
    if((mediaType==='series')!==(kind==='season'))throw new Error('INVALID_RELEASE_KIND');
    const match=and(eq(subscriptions.userId,userId),eq(subscriptions.mediaType,mediaType),eq(subscriptions.tmdbId,tmdbId),eq(subscriptions.kind,kind),eq(subscriptions.country,country));
    const existing=(await this.db.select().from(subscriptions).where(match))[0];
    if(!enabled){
      // Preserve a series opt-out so automatic Seen enrolment cannot turn it back on.
      await this.db.insert(subscriptions).values({id:randomUUID(),userId,mediaType,tmdbId,kind,country,enabled:false})
        .onConflictDoUpdate({target:identity,set:{enabled:false,revision:sql`${subscriptions.revision}+1`}});
      return;
    }
    if(existing?.enabled)return;
    const info=await this.catalog.releases?.(mediaType,tmdbId,country);
    if(!info)throw new Error('RELEASE_DATA_UNAVAILABLE');
    const profile=(await this.db.select().from(profiles).where(eq(profiles.userId,userId)))[0];
    const today=calendarDay(now,profile?.timezone);
    const delivered=eventKeys(existing?.deliveredJson??'[]');
    if(kind!=='season'&&delivered.length&&(
      kind==='digital'||!info.releases.some(r=>r.kind===kind&&!delivered.includes(r.key)&&r.alertEligible!==false&&(r.date===null||r.date>today))
    ))throw new Error('RELEASE_ALREADY_DELIVERED');
    const baselineJson=JSON.stringify(info.releases.filter(r=>r.date&&r.date<=today).map(r=>r.key));
    const result=await this.db.run(sql`INSERT INTO release_subscriptions
      (id,user_id,media_type,tmdb_id,kind,country,enabled,baseline_json,initialized,created_at)
      SELECT ${randomUUID()},${userId},${mediaType},${tmdbId},${kind},${country},1,${baselineJson},1,${+now}
      WHERE EXISTS(SELECT 1 FROM profiles WHERE user_id=${userId} AND country=${country})
        AND (SELECT count(*) FROM release_subscriptions WHERE user_id=${userId} AND enabled=1)<200
      ON CONFLICT (user_id,media_type,tmdb_id,kind,country) DO UPDATE SET
        enabled=1, baseline_json=excluded.baseline_json, initialized=1, fulfilled=0,
        checked_at=0, revision=release_subscriptions.revision+1
      WHERE release_subscriptions.enabled=0 AND release_subscriptions.revision=${existing?.revision??-1}`);
    if(!result.rowsAffected&&!(await this.db.select().from(subscriptions).where(match))[0]?.enabled){
      throw new Error('RELEASE_FOLLOW_CONFLICT');
    }
  }
  async inbox(userId:string,country:string,offset=0,pending=false){
    const rows=await this.db.select().from(notifications).where(and(eq(notifications.userId,userId),eq(notifications.country,country),pending?and(isNull(notifications.popupAt),isNull(notifications.readAt)):undefined)).orderBy(desc(notifications.createdAt),desc(notifications.id)).limit(31).offset(offset);
    return {items:rows.slice(0,30),hasMore:rows.length>30};
  }
  async acknowledge(userId:string,ids:string[],kind:'read'|'popup'){
    if(!ids.length)return;
    await this.db.update(notifications).set(kind==='read'?{readAt:new Date()}:{popupAt:new Date()}).where(and(eq(notifications.userId,userId),inArray(notifications.id,ids)));
  }
  async sync(now=new Date(),limit=200){
    // Set-based insertion, no title calls per history row, and never override opt-outs.
    await this.db.run(sql`INSERT OR IGNORE INTO release_subscriptions
      (id,user_id,media_type,tmdb_id,kind,country,enabled,baseline_json,initialized,created_at,checked_at)
      SELECT lower(hex(randomblob(16))),h.user_id,'series',h.tmdb_id,'season',p.country,1,'[]',0,${+now},0
      FROM watch_history h JOIN release_settings s ON s.user_id=h.user_id JOIN profiles p ON p.user_id=h.user_id
      WHERE h.media_type='series' AND s.follow_seen_series=1`);
    const rows=await this.db.select({subscription:subscriptions,timezone:profiles.timezone}).from(subscriptions)
      .innerJoin(profiles,and(eq(profiles.userId,subscriptions.userId),eq(profiles.country,subscriptions.country)))
      .where(and(eq(subscriptions.enabled,true),sql`(${subscriptions.kind}!='season' OR (EXISTS(SELECT 1 FROM release_settings rs WHERE rs.user_id=${subscriptions.userId} AND rs.follow_seen_series=1) AND EXISTS(SELECT 1 FROM watch_history h WHERE h.user_id=${subscriptions.userId} AND h.media_type='series' AND h.tmdb_id=${subscriptions.tmdbId})))`))
      .orderBy(subscriptions.checkedAt,subscriptions.id).limit(limit);
    const cache=new Map<string,Promise<ReleaseInfo|undefined>>();
    let checked=0,created=0,failed=0;
    for(const {subscription:s,timezone} of rows){
      try{
        const key=`${s.mediaType}:${s.tmdbId}:${s.country}`;
        if(!cache.has(key))cache.set(key,this.catalog.releases?.(s.mediaType,s.tmdbId,s.country)??Promise.resolve(undefined));
        const info=await cache.get(key);if(!info)throw new Error('RELEASE_DATA_UNAVAILABLE');
        const today=calendarDay(now,timezone);
        const current=and(eq(subscriptions.id,s.id),eq(subscriptions.revision,s.revision),eq(subscriptions.enabled,true),
          sql`EXISTS(SELECT 1 FROM profiles p WHERE p.user_id=${subscriptions.userId} AND p.country=${subscriptions.country})`,
          sql`(${subscriptions.kind}!='season' OR (
            EXISTS(SELECT 1 FROM release_settings rs WHERE rs.user_id=${subscriptions.userId} AND rs.follow_seen_series=1)
            AND EXISTS(SELECT 1 FROM watch_history h WHERE h.user_id=${subscriptions.userId} AND h.media_type='series' AND h.tmdb_id=${subscriptions.tmdbId})))`);
        if(!s.initialized){
          await this.db.update(subscriptions).set({initialized:true,baselineJson:JSON.stringify(info.releases.filter(r=>r.date&&r.date<=today).map(r=>r.key)),checkedAt:now,revision:s.revision+1}).where(current);
          checked++;continue;
        }
        const delivered=eventKeys(s.deliveredJson);
        const seen=new Set([...eventKeys(s.baselineJson),...delivered]);
        const due=eligibleReleases(info,s.kind,[...seen],today);
        const events=s.kind==='digital'?due.slice(0,1):due;
        const inserts=events.map(event=>{
          const body=event.kind==='season'?`Season ${event.season} premiered on ${event.date}.`:event.reissue?`Back in cinemas in ${s.country} from ${event.date}.`:`${event.kind==='cinema'?'Cinema':'Digital'} release in ${s.country}: ${event.date}.`;
          delivered.push(event.key);
          seen.add(event.key);
          return this.db.insert(notifications).select(sql`
            SELECT ${randomUUID()}, user_id, id, ${event.key}, country, media_type, tmdb_id,
              ${info.title}, ${body}, ${event.date!}, NULL, NULL, ${+now}
            FROM release_subscriptions WHERE ${current}
          `).onConflictDoNothing({target:[notifications.subscriptionId,notifications.eventKey]});
        });
        const hasPendingReturn=s.kind==='cinema'&&pendingCinemaReturn(info.releases,seen,today);
        const fulfilled=s.kind!=='season'&&delivered.length>0&&!hasPendingReturn;
        const update=this.db.update(subscriptions).set({checkedAt:now,revision:s.revision+1,
          deliveredJson:JSON.stringify(delivered),...(fulfilled?{fulfilled:true,enabled:false}:{})}).where(current);
        // The atomic batch makes the inbox insert and event retirement one write.
        // The revision also rejects provider results from before a pause or re-enable.
        const [first,...rest]=inserts;
        if(first){
          const results=await this.db.batch([first,...rest,update]);
          created+=results.slice(0,-1).reduce((sum,result)=>sum+result.rowsAffected,0);
        }else{
          await update;
        }
        checked++;
      }catch{failed++;await this.db.update(subscriptions).set({checkedAt:now}).where(and(eq(subscriptions.id,s.id),eq(subscriptions.revision,s.revision)));}
    }
    // Inbox entries cascade with subscriptions and account deletion.
    return {checked,created,failed,atCapacity:rows.length===limit};
  }
}
