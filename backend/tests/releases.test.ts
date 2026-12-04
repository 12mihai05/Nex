import {it,expect,vi} from 'vitest';
import {createClient} from '@libsql/client';
import {drizzle} from 'drizzle-orm/libsql';
import {migrate} from 'drizzle-orm/libsql/migrator';
import {readMigrationFiles} from 'drizzle-orm/migrator';
import {eq} from 'drizzle-orm';
import * as schema from '../src/db/schema.js';
import {calendarDay,movieReleases,seriesReleases,releaseDate,type ReleaseInfo} from '../src/domain/releases.js';
import {ReleaseTracking,eligibleReleases,movieAlerts} from '../src/services/release-tracking.js';
import {FixtureTmdbRepository,LiveTmdbRepository} from '../src/repositories/tmdb-repository.js';
import {scoreCandidate} from '../src/services/recommendation.js';
import {filterQuerySchema} from '../src/domain/types.js';
import {fixtureCatalog} from '../src/fixtures/catalog.js';
import {EpgService} from '../src/services/epg/service.js';

const migrationsFolder=new URL('../drizzle',import.meta.url).pathname.replace(/^\/(\w:)/,'$1');
async function database(){const client=createClient({url:':memory:'});await client.execute('PRAGMA foreign_keys=ON');const db=drizzle(client,{schema});await migrate(db,{migrationsFolder});return {client,db};}

const day=(date:string)=>new Date(`${date}T12:00:00Z`);
const movieRelease=(kind:'cinema'|'digital',date:string,key=`${kind}:RO`):ReleaseInfo['releases'][number]=>({
  key,kind,date,season:null,country:'RO',reissue:key.includes(':reissue:'),
});
it('preserves date-only values, rejects impossible dates and uses viewer day',()=>{
  expect(releaseDate('2027-02-30')).toBeNull();expect(releaseDate('')).toBeNull();expect(releaseDate('2028-02-29T00:00:00Z')).toBe('2028-02-29');
  expect(calendarDay(new Date('2026-10-10T22:30:00Z'),'Europe/Bucharest')).toBe('2026-10-11');
});
it('selects only local cinema/digital dates, ignores festival premieres and specials',()=>{
  const data={results:[{iso_3166_1:'US',release_dates:[{type:3,release_date:'2026-10-10'}]},{iso_3166_1:'RO',release_dates:[{type:1,release_date:'2026-10-01'},{type:3,release_date:'2026-10-15'},{type:4,release_date:'2026-11-10'}]}]};
  expect(movieReleases(data,'RO').map(r=>r.date)).toEqual(['2026-10-15','2026-11-10']);expect(movieReleases(data,'MD')).toEqual([]);
  expect(seriesReleases({seasons:[{season_number:0,air_date:'2026-10-01'},{season_number:2,air_date:null}]})).toEqual([{key:'season:2',kind:'season',date:null,season:2,country:null}]);
});
it('postponements, baseline and expiry prevent premature or stale alerts',()=>{
  const info:ReleaseInfo={title:'Example',releases:[{key:'season:2',kind:'season',date:'2026-10-10',season:2,country:null}]};
  expect(eligibleReleases(info,'season',[],'2026-10-09')).toEqual([]);
  expect(eligibleReleases(info,'season',['season:2'],'2026-10-10')).toEqual([]);
  expect(eligibleReleases(info,'season',[],'2026-10-18')).toEqual([]);
  expect(eligibleReleases(info,'season',[],'2026-10-11')).toHaveLength(1);
});
it('distinguishes marked or clearly separated cinema returns from opening-week dates',()=>{
  const data={results:[{iso_3166_1:'RO',release_dates:[
    {type:2,release_date:'2030-01-03'},
    {type:3,release_date:'2030-01-05'},
    {type:3,release_date:'2030-01-06'},
    {type:3,release_date:'2030-05-01',note:'Re-release'},
    {type:3,release_date:'2030-05-01',note:'Re-release'},
    {type:3,release_date:'2032-04-15'},
    {type:3,release_date:'2032-04-17'},
  ]}]};
  expect(movieReleases(data,'RO').map(r=>[r.date,r.reissue??false])).toEqual([
    ['2030-01-03',false],['2030-05-01',true],['2032-04-15',true],
  ]);
});
it('a subscribed cinema return notifies once without replaying the old premiere',async()=>{
  const {client,db}=await database();
  const info:ReleaseInfo={title:'Fight Club',releases:[
    {key:'cinema:RO',kind:'cinema',date:'1999-10-15',season:null,country:'RO'},
    {key:'cinema:RO:reissue:2030-11-23',kind:'cinema',date:'2030-11-23',season:null,country:'RO',reissue:true,alertEligible:true},
  ]};
  const tracking=new ReleaseTracking(Object.assign(new FixtureTmdbRepository(),{releases:async()=>info}),db);
  try{
    await db.insert(schema.user).values({id:'return-user',name:'Test',email:'return@example.test'});
    await db.insert(schema.profiles).values({userId:'return-user',country:'RO'});
    await tracking.follow('return-user','movie',550,'cinema','RO',true);
    expect((await tracking.sync(new Date('2030-11-22T12:00:00Z'))).created).toBe(0);
    expect((await tracking.sync(new Date('2030-11-23T12:00:00Z'))).created).toBe(1);
    expect((await tracking.sync(new Date('2030-11-23T13:00:00Z'))).created).toBe(0);
    expect((await tracking.inbox('return-user','RO')).items[0]!.body).toContain('Back in cinemas');
  }finally{client.close();}
});
it('retains announced cinema dates and retires each delivered event across concurrent syncs and deleted inbox items',async()=>{
  const {client,db}=await database();
  const premiere=movieRelease('cinema','2030-01-03');
  const digital=movieRelease('digital','2030-02-01');
  const firstReturn=movieRelease('cinema','2030-03-01','cinema:RO:reissue:2030-03-01');
  const nextReturn=movieRelease('cinema','2030-04-01','cinema:RO:reissue:2030-04-01');
  const info:ReleaseInfo={title:'A movie',releases:[premiere,digital,firstReturn,nextReturn]};
  const lookup=vi.fn(async()=>info);
  const tracking=new ReleaseTracking(Object.assign(new FixtureTmdbRepository(),{releases:lookup}),db);
  try{
    await db.insert(schema.user).values({id:'u',name:'Test',email:'release@example.test'});
    await db.insert(schema.profiles).values({userId:'u',country:'RO'});
    await tracking.follow('u','movie',42,'cinema','RO',true,day('2030-01-01'));
    await tracking.follow('u','movie',42,'digital','RO',true,day('2030-01-01'));
    const overlapping=await Promise.all([tracking.sync(day('2030-01-03')),tracking.sync(day('2030-01-03'))]);
    expect(overlapping.reduce((sum,result)=>sum+result.created,0)).toBe(1);
    const notification=(await tracking.inbox('u','RO')).items[0]!;
    await tracking.acknowledge('u',[notification.id],'popup');
    await db.delete(schema.releaseNotifications).where(eq(schema.releaseNotifications.id,notification.id));
    expect((await tracking.sync(day('2030-01-04'))).created).toBe(0);
    expect((await tracking.sync(day('2030-02-01'))).created).toBe(1);
    expect(movieAlerts(info,await tracking.list('u'),'2030-02-01')).toEqual([
      {kind:'cinema',enabled:true,actionable:true,allowUnknown:false},
      {kind:'digital',enabled:false,actionable:false,allowUnknown:false},
    ]);
    firstReturn.alertEligible=false;
    expect((await tracking.sync(day('2030-03-01'))).created).toBe(0);
    firstReturn.alertEligible=true;
    expect((await tracking.sync(day('2030-03-02'))).created).toBe(1);
    nextReturn.alertEligible=false;
    expect((await tracking.sync(day('2030-04-01'))).created).toBe(0);
    expect((await tracking.sync(day('2030-04-09'))).created).toBe(0);
    lookup.mockClear();
    expect((await tracking.sync(day('2030-04-10'))).checked).toBe(0);
    expect(lookup).not.toHaveBeenCalled();
    expect((await tracking.inbox('u','RO')).items.map(item=>item.eventKey)).toEqual([firstReturn.key,digital.key]);
    expect((await tracking.list('u')).every(row=>row.fulfilled&&!row.enabled)).toBe(true);

    const later=movieRelease('cinema','2030-05-01','cinema:RO:reissue:2030-05-01');
    info.releases.push(later);
    expect(movieAlerts(info,await tracking.list('u'),'2030-04-10')[0]).toMatchObject({enabled:false,actionable:true});
    await tracking.follow('u','movie',42,'cinema','RO',true,day('2030-04-10'));
    later.date='2030-05-15';
    expect((await tracking.sync(day('2030-05-01'))).created).toBe(0);
    expect((await tracking.sync(day('2030-05-15'))).created).toBe(1);
    expect((await tracking.list('u')).every(row=>row.fulfilled&&!row.enabled)).toBe(true);
  }finally{client.close();}
});
it('migrates inbox evidence before independently retiring digital alerts and checking known cinema returns',async()=>{
  const client=createClient({url:':memory:'});
  const db=drizzle(client,{schema});
  const migrations=readMigrationFiles({migrationsFolder});
  const fulfillment=migrations.pop()!;
  try{
    await client.batch(migrations.flatMap(migration=>migration.sql),'write');
    await db.insert(schema.user).values({id:'u',name:'Test',email:'legacy@example.test'});
    await db.insert(schema.profiles).values({userId:'u',country:'RO'});
    for(const kind of ['cinema','digital','paused-digital'] as const){
      const eventKind=kind==='cinema'?'cinema':'digital';
      await client.execute({
        sql:"INSERT INTO release_subscriptions(id,user_id,media_type,tmdb_id,kind,country,enabled,initialized) VALUES(?,'u','movie',?,?,'RO',?,1)",
        args:[kind,kind==='paused-digital'?43:42,eventKind,kind==='paused-digital'?0:1],
      });
      await db.insert(schema.releaseNotifications).values({
        id:kind,subscriptionId:kind,userId:'u',eventKey:`${eventKind}:RO`,country:'RO',mediaType:'movie',
        tmdbId:kind==='paused-digital'?43:42,title:'A movie',body:'Delivered',releaseDate:'2030-01-01',
      });
    }
    await client.batch(fulfillment.sql,'write');
    const legacy=await db.select().from(schema.releaseSubscriptions);
    expect(legacy.find(row=>row.id==='digital')).toMatchObject({enabled:false,fulfilled:true,deliveredJson:'["digital:RO"]'});
    expect(legacy.find(row=>row.id==='paused-digital')).toMatchObject({enabled:false,fulfilled:false,deliveredJson:'["digital:RO"]'});
    await db.delete(schema.releaseNotifications);
    const info={title:'A movie',releases:[movieRelease('cinema','2030-01-02'),movieRelease('cinema','2030-02-01','cinema:RO:reissue:2030-02-01')]};
    const lookup=vi.fn(async()=>info);
    const tracking=new ReleaseTracking(Object.assign(new FixtureTmdbRepository(),{releases:lookup}),db);
    expect((await tracking.sync(day('2030-01-02'))).created).toBe(0);
    expect((await tracking.sync(day('2030-02-01'))).created).toBe(1);
    lookup.mockClear();
    expect((await tracking.sync(day('2030-02-02'))).checked).toBe(0);
    expect(lookup).not.toHaveBeenCalled();
  }finally{client.close();}
});
it('rejects a stale sync after pausing and re-enabling while the provider request was in flight',async()=>{
  const {client,db}=await database();
  const info={title:'A movie',releases:[movieRelease('cinema','2030-01-03')]};
  const lookup=vi.fn(async()=>info);
  const tracking=new ReleaseTracking(Object.assign(new FixtureTmdbRepository(),{releases:lookup}),db);
  try{
    await db.insert(schema.user).values({id:'u',name:'Test',email:'pause@example.test'});
    await db.insert(schema.profiles).values({userId:'u',country:'RO'});
    await tracking.follow('u','movie',42,'cinema','RO',true,day('2030-01-01'));
    let started!:()=>void;
    let respond!:(value:ReleaseInfo)=>void;
    const requestStarted=new Promise<void>(resolve=>{started=resolve;});
    const response=new Promise<ReleaseInfo>(resolve=>{respond=resolve;});
    lookup.mockImplementationOnce(()=>{started();return response;});
    const oldSync=tracking.sync(day('2030-01-03'));
    await requestStarted;
    await tracking.follow('u','movie',42,'cinema','RO',false);
    await tracking.follow('u','movie',42,'cinema','RO',true,day('2030-01-03'));
    respond(info);
    expect((await oldSync).created).toBe(0);
    expect((await tracking.sync(day('2030-01-03'))).created).toBe(0);
    expect((await tracking.list('u'))[0]).toMatchObject({enabled:true,fulfilled:false});
  }finally{client.close();}
});
it('unreleased content is searchable but not a normal recommendation',()=>{
  const item={...fixtureCatalog[0]!,releaseDate:'2099-01-01'};
  const state={viewerIds:['u'],taste:[],temporaryMoods:[],ownedProviderIds:[],watchedIds:new Set<number>(),watchlistIds:new Set<number>()};
  expect(scoreCandidate(item,filterQuerySchema.parse({intent:'DISCOVERY'}),state)).toBeNull();
  expect(scoreCandidate(item,filterQuerySchema.parse({intent:'TITLE_LOOKUP'}),state)).not.toBeNull();
});
it('regional upcoming is paginated and never filtered by rating/provider',async()=>{
  const {client,db}=await database();
  try{
    const fetcher=vi.fn(async(url:URL)=>{
      if(url.pathname.endsWith('/release_dates'))return new Response(JSON.stringify({results:[{iso_3166_1:'RO',release_dates:[{type:3,release_date:url.pathname.includes('/1/')?'2026-10-20':'2020-01-01'}]}]}));
      expect(url.searchParams.get('region')).toBe('RO');expect(url.searchParams.get('with_release_type')).toBe('3|2');
      expect(url.searchParams.has('vote_count.gte')).toBe(false);expect(url.searchParams.has('with_watch_providers')).toBe(false);
      return new Response(JSON.stringify({results:[{id:1,title:'Future',release_date:'2026-10-20',vote_count:0,vote_average:0},{id:2,title:'Old',release_date:'2020-01-01'},{id:3,title:'Unknown',release_date:''}],total_pages:3}));
    });vi.stubGlobal('fetch',fetcher);
    const result=await new LiveTmdbRepository('synthetic',db).upcoming('RO','2026-10-10',1);
    expect(result.hasMore).toBe(true);expect(result.items).toHaveLength(1);expect(result.items[0]).toMatchObject({metadataOnly:true,releaseCountry:'RO',rating:null});
  }finally{vi.unstubAllGlobals();client.close();}
});
it('inbox baselines Seen series, deduplicates and isolates users, read state and countries',async()=>{
  const {client,db}=await database();const catalog=new FixtureTmdbRepository();
  let info:ReleaseInfo={title:'A series',releases:[{key:'season:1',kind:'season',date:'2020-01-01',season:1,country:null}]};
  const tracked=new ReleaseTracking(Object.assign(catalog,{releases:async()=>info}),db);
  try{
    await db.insert(schema.user).values([{id:'a',name:'A',email:'a@example.test'},{id:'b',name:'B',email:'b@example.test'}]);
    await db.insert(schema.profiles).values({userId:'a',country:'RO'});
    await db.insert(schema.watchHistory).values({id:'h',userId:'a',mediaType:'series',tmdbId:12,watchedAt:new Date(),titleSnapshot:'A series'});
    await tracked.setAuto('a',true);
    expect((await tracked.sync(new Date('2030-01-01T12:00:00Z'))).created).toBe(0);
    info={...info,releases:[...info.releases,{key:'season:2',kind:'season',date:'2030-01-02',season:2,country:null}]};
    expect((await tracked.sync(new Date('2030-01-02T12:00:00Z'))).created).toBe(1);
    expect((await tracked.sync(new Date('2030-01-03T12:00:00Z'))).created).toBe(0);
    const inbox=await tracked.inbox('a','RO');expect(inbox.items).toHaveLength(1);
    const id=inbox.items[0]!.id;
    expect((await tracked.inbox('b','RO')).items).toHaveLength(0);
    expect((await tracked.inbox('a','GB')).items).toHaveLength(0);
    await tracked.acknowledge('b',[id],'read');
    expect((await tracked.inbox('a','RO',0,true)).items).toHaveLength(1);
    await tracked.acknowledge('a',[id],'popup');
    expect((await tracked.inbox('a','RO',0,true)).items).toHaveLength(0);
    expect((await tracked.inbox('a','RO')).items[0]!.readAt).toBeNull();
    await tracked.acknowledge('a',[id],'read');
    expect((await tracked.inbox('a','RO')).items[0]!.readAt).not.toBeNull();
    await tracked.setAuto('a',false);
    info={...info,releases:[...info.releases,{key:'season:3',kind:'season',date:'2030-01-03',season:3,country:null}]};
    expect((await tracked.sync(new Date('2030-01-03T12:00:00Z'))).created).toBe(0);
    await tracked.setAuto('a',true);
    expect((await tracked.sync(day('2030-01-04'))).created).toBe(1);
    expect((await tracked.list('a'))[0]).toMatchObject({enabled:true,fulfilled:false});
    await db.delete(schema.user).where(eq(schema.user.id,'a'));
    expect(await db.select().from(schema.releaseNotifications)).toHaveLength(0);
    expect(await db.select().from(schema.releaseSubscriptions)).toHaveLength(0);
  }finally{client.close();}
});
it('provider failure retries without losing alerts; opt-out and country changes suppress new entries',async()=>{
  const {client,db}=await database();const catalog=new FixtureTmdbRepository();
  const info:ReleaseInfo={title:'Future film',releases:[{key:'cinema:RO',kind:'cinema',date:'2030-01-02',season:null,country:'RO'}]};
  let fail=false;
  const tracked=new ReleaseTracking(Object.assign(catalog,{releases:async()=>{if(fail)throw Error('PROVIDER');return info;}}),db);
  try{
    await db.insert(schema.user).values({id:'a',name:'A',email:'a@example.test'});await db.insert(schema.profiles).values({userId:'a'});
    await tracked.follow('a','movie',42,'cinema','RO',true);
    fail=true;expect((await tracked.sync(new Date('2030-01-02T12:00:00Z'))).failed).toBe(1);
    fail=false;expect((await tracked.sync(new Date('2030-01-03T12:00:00Z'))).created).toBe(1);
    await tracked.follow('a','movie',43,'cinema','RO',true);
    await db.update(schema.profiles).set({country:'GB'}).where(eq(schema.profiles.userId,'a'));
    expect((await tracked.sync(new Date('2030-01-04T12:00:00Z'))).created).toBe(0);
    await tracked.follow('a','movie',43,'cinema','RO',false);
    await db.update(schema.profiles).set({country:'RO'}).where(eq(schema.profiles.userId,'a'));
    expect((await tracked.sync(new Date('2030-01-04T12:00:00Z'))).created).toBe(0);
  }finally{client.close();}
});
it('inbox pagination has stable non-overlapping batches and read does not reorder them',async()=>{
  const {client,db}=await database();const tracked=new ReleaseTracking(new FixtureTmdbRepository(),db);
  try{
    await db.insert(schema.user).values({id:'a',name:'A',email:'a@example.test'});
    await db.insert(schema.releaseSubscriptions).values({id:'s',userId:'a',mediaType:'series',tmdbId:1,kind:'season',country:'RO'});
    await db.insert(schema.releaseNotifications).values(Array.from({length:35},(_,i)=>({id:String(i).padStart(3,'0'),userId:'a',subscriptionId:'s',eventKey:String(i),country:'RO',mediaType:'series' as const,tmdbId:1,title:'Series',body:'New season',releaseDate:'2030-01-01',createdAt:new Date('2030-01-01')})));
    const page1=await tracked.inbox('a','RO');expect(page1.items).toHaveLength(30);expect(page1.hasMore).toBe(true);
    await tracked.acknowledge('a',[page1.items[0]!.id],'read');
    const page2=await tracked.inbox('a','RO',30);expect(page2.items).toHaveLength(5);expect(page2.hasMore).toBe(false);
    expect(new Set([...page1.items,...page2.items].map(i=>i.id)).size).toBe(35);
  }finally{client.close();}
});
it('formats known legacy inbox events by date and kind while preserving unclassified prose',async()=>{
  const {client,db}=await database();
  const tracking=new ReleaseTracking(new FixtureTmdbRepository(),db);
  try{
    await db.insert(schema.user).values({id:'a',name:'A',email:'a@example.test'});
    await db.insert(schema.releaseSubscriptions).values([
      {id:'cinema',userId:'a',mediaType:'movie',tmdbId:1,kind:'cinema',country:'RO'},
      {id:'digital',userId:'a',mediaType:'movie',tmdbId:1,kind:'digital',country:'RO'},
      {id:'series',userId:'a',mediaType:'series',tmdbId:2,kind:'season',country:'RO'},
    ]);
    const examples=[
      {id:'initial',subscriptionId:'cinema',eventKey:'cinema:RO',releaseDate:'2026-05-03',body:'Cinema release in RO: 2026-05-03.'},
      {id:'return',subscriptionId:'cinema',eventKey:'cinema:RO:reissue:2028-02-29',releaseDate:'2028-02-29',body:'An older message.'},
      {id:'digital',subscriptionId:'digital',eventKey:'digital:RO',releaseDate:'2026-03-05',body:'Digital release in RO: 2026-03-05.'},
      {id:'legacy',subscriptionId:'cinema',eventKey:'unknown-id',releaseDate:'2028-02-29',body:'An unclassified message.'},
    ];
    await db.insert(schema.releaseNotifications).values([
      ...examples.map(row=>({...row,mediaType:'movie' as const,tmdbId:1,userId:'a',country:'RO',title:'Film'})),
      {id:'season',subscriptionId:'series',userId:'a',country:'RO',mediaType:'series',tmdbId:2,title:'Series',
        eventKey:'season:4',releaseDate:'2026-05-03',body:'Season 4 premiered on 2026-05-03.'},
    ]);
    const {items}=await tracking.inbox('a','RO',0,true);
    const byId=Object.fromEntries(items.map(item=>[item.id,item]));
    expect(byId.initial).toMatchObject({
      body:'In cinemas in Romania from 3 May 2026.',releaseDate:'2026-05-03',
      release:{kind:'cinema',countryName:'Romania',reissue:false},
    });
    expect(byId.return?.body).toBe('Back in cinemas in Romania from 29 February 2028.');
    expect(byId.digital?.body).toBe('Digital release in Romania on 5 March 2026.');
    expect(byId.season).toMatchObject({body:'Season 4 premiered on 3 May 2026.',release:{season:4,countryName:null}});
    expect(byId.legacy?.body).toBe('An unclassified message.');
    expect(byId.legacy).not.toHaveProperty('release');
    expect((await db.select().from(schema.releaseNotifications)).find(row=>row.id==='initial')?.body)
      .toBe('Cinema release in RO: 2026-05-03.');
  }finally{client.close();}
});
it('search repairs a narrow typo without filtering unreleased/unavailable titles',async()=>{
  const {client,db}=await database();
  try{
    const fetcher=vi.fn(async(url:URL)=>new Response(JSON.stringify({results:url.searchParams.get('query')==='doomsday'?[{id:42,media_type:'movie',title:'Avengers: Doomsday',release_date:'2099-01-01'},{id:43,media_type:'movie',title:'Doomsday'}]:[]})));
    vi.stubGlobal('fetch',fetcher);const catalog=new LiveTmdbRepository('synthetic',db);
    const found=await catalog.search({query:'Avangers Doomsday',region:'RO',summaryOnly:true});
    expect(found.map(i=>i.id)).toEqual([42]);expect(found[0]!.availability).toEqual([]);
  }finally{vi.unstubAllGlobals();client.close();}
});
it('programme enrichment is country-scoped, confidence-gated and survives provider failure',async()=>{
  const {client,db}=await database();const catalog=new FixtureTmdbRepository();const getTitle=vi.spyOn(catalog,'getTitle');
  try{
    await db.insert(schema.channels).values({id:'c',sourceId:'fixture',externalId:'c',displayName:'Channel',country:'RO'});
    await db.insert(schema.epgPrograms).values({id:'p',sourceId:'fixture',sourceProgramId:'p',channelId:'c',title:'Programme',description:'EPG plot',startAt:new Date(),endAt:new Date(Date.now()+3600000),matchedTmdbId:fixtureCatalog[0]!.id,matchedMediaType:'movie',matchConfidence:.7});
    const epg=new EpgService(db,undefined,catalog);
    expect((await epg.programmeDetails('p','RO')).cast).toEqual([]);expect(getTitle).not.toHaveBeenCalled();
    await expect(epg.programmeDetails('p','GB')).rejects.toThrow('PROGRAM_NOT_FOUND');
    await db.update(schema.epgPrograms).set({matchConfidence:.99}).where(eq(schema.epgPrograms.id,'p'));
    expect((await epg.programmeDetails('p','RO')).description).toBe('EPG plot');expect(getTitle).toHaveBeenCalledTimes(1);
    getTitle.mockRejectedValueOnce(new Error('PROVIDER_UNAVAILABLE'));
    expect(await epg.programmeDetails('p','RO')).toMatchObject({description:'EPG plot',cast:[]});
  }finally{client.close();}
});
