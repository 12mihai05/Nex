import {fileURLToPath} from 'node:url';
import {createClient} from '@libsql/client';
import {eq,and} from 'drizzle-orm';
import {drizzle} from 'drizzle-orm/libsql';
import {migrate} from 'drizzle-orm/libsql/migrator';
import {expect,it,vi} from 'vitest';
import * as schema from '../src/db/schema.js';
import {fixtureCatalog} from '../src/fixtures/catalog.js';
import {FixtureTmdbRepository} from '../src/repositories/tmdb-repository.js';
import {LibraryService,libraryQuery} from '../src/services/library.js';

async function setup(){
  const client=createClient({url:':memory:'});
  const db=drizzle(client,{schema});
  await migrate(db,{migrationsFolder:fileURLToPath(new URL('../drizzle/',import.meta.url))});
  await db.insert(schema.user).values([
    {id:'a',name:'A',email:'a@example.test'},
    {id:'b',name:'B',email:'b@example.test'},
  ]);
  return {client,db};
}

it('pages sparse title, runtime, genre and regional streaming matches with stable ties and account isolation',async()=>{
  const {client,db}=await setup();
  const savedAt=new Date('2029-01-01');
  const expiresAt=new Date('2099-01-01');
  const catalog=Object.assign(new FixtureTmdbRepository(),{getTitle:vi.fn(async()=>null)});
  const service=new LibraryService(catalog,db);
  try{
    const entries=Array.from({length:125},(_,i)=>{
      const tmdbId=i+1;
      return {id:`seen-${tmdbId}`,userId:'a',tmdbId,mediaType:'movie' as const,titleSnapshot:`Movie ${tmdbId}`,
        posterPath:'saved-art',createdAt:savedAt,watchedAt:savedAt};
    });
    await db.insert(schema.watchHistory).values([...entries,{
      ...entries[0]!,id:'other',userId:'b',tmdbId:999,titleSnapshot:'Hidden membership',
    }]);
    await db.insert(schema.tmdbCache).values(entries.flatMap(({tmdbId})=>{
      const item={...fixtureCatalog[0]!,id:tmdbId,title:tmdbId<=21?`Page group ${tmdbId}`:`Movie ${tmdbId}`,
        originalTitle:tmdbId<=25?'În foc':'Something else',genres:['Drama'],runtimeMinutes:120};
      const availability=[{providerId:8,providerName:'Test',logoUrl:null,owned:true,
        access:tmdbId%2===0?'free':'ads'}];
      return [
        {cacheKey:`title:movie:${tmdbId}:RO`,kind:'metadata',payloadJson:JSON.stringify(item),expiresAt},
        {cacheKey:`availability:v2:movie:${tmdbId}:RO`,kind:'availability',payloadJson:JSON.stringify({availability}),expiresAt},
        {cacheKey:`title:movie:${tmdbId}:GB`,kind:'metadata',payloadJson:JSON.stringify(item),expiresAt},
        {cacheKey:`availability:v2:movie:${tmdbId}:GB`,kind:'availability',payloadJson:JSON.stringify({availability:[]}),expiresAt},
      ];
    }));
    const filters={shelf:'seen',type:'movie',q:'ÎN FOC',genre:'drama',min:'100',max:'130',providers:'8'};
    const get=(cursor?:string,country='RO')=>service.page('a',country,[],libraryQuery.parse({...filters,cursor}));
    const first=await get();
    expect(first).toMatchObject({items:[],total:125,hasMore:true,unavailable:0});
    const full=await get(first.nextCursor!);
    expect(full.items.map(item=>item.id)).toEqual(Array.from({length:20},(_,i)=>25-i));
    expect(full.items.every(item=>item.availability?.[0]?.owned===false)).toBe(true);
    expect(full.hasMore).toBe(true);
    await db.delete(schema.watchHistory).where(and(eq(schema.watchHistory.userId,'a'),eq(schema.watchHistory.tmdbId,4)));
    const last=await get(full.nextCursor!);
    expect(last.items.map(item=>item.id)).toEqual([5,3,2,1]);
    expect(last.hasMore).toBe(false);
    expect(last.nextCursor).toBeNull();
    const single=await service.page('a','RO',[8],libraryQuery.parse({...filters,q:'Movie 125'}));
    expect(single.items.map(item=>item.id)).toEqual([125]);
    expect(single.items[0]?.availability?.[0]?.owned).toBe(true);
    for(const [q,expected] of [
      ['Page group',Array.from({length:21},(_,i)=>21-i).filter(id=>id!==4)],
      ['No matches',[]],
    ] as const){
      const head=await service.page('a','RO',[],libraryQuery.parse({...filters,q}));
      const tail=await service.page('a','RO',[],libraryQuery.parse({...filters,q,cursor:head.nextCursor}));
      expect([...head.items,...tail.items].map(item=>item.id)).toEqual(expected);
      expect(tail.hasMore).toBe(false);
    }
    const outside=await get(undefined,'GB');
    expect(outside.items).toEqual([]);
    expect((await get(outside.nextCursor!,'GB')).items).toEqual([]);
    expect(await service.page('b','RO',[],libraryQuery.parse({shelf:'seen'}))).toMatchObject({
      items:[{id:999,title:'Hidden membership'}],total:1,hasMore:false,
    });
    expect(catalog.getTitle).not.toHaveBeenCalled();
  }finally{client.close();}
});

it('treats an expired offer as unknown until a current regional lookup succeeds',async()=>{
  const {client,db}=await setup();
  const source={...fixtureCatalog[0]!,id:42};
  const getTitle=vi.fn(async()=>({...source,availability:[],availabilityStatus:'unavailable' as const}));
  const library=new LibraryService(Object.assign(new FixtureTmdbRepository(),{getTitle}),db);
  try{
    await db.insert(schema.watchlist).values({userId:'a',tmdbId:42,mediaType:'movie',titleSnapshot:source.title});
    const offers={availability:source.availability};
    await db.insert(schema.tmdbCache).values([
      {cacheKey:'title:movie:42:RO',kind:'metadata',payloadJson:JSON.stringify(source),expiresAt:new Date('2099-01-01')},
      {cacheKey:'availability:v2:movie:42:RO',kind:'availability',payloadJson:JSON.stringify(offers),expiresAt:new Date('2020-01-01')},
      {cacheKey:'availability:v2:movie:42:GB',kind:'availability',payloadJson:JSON.stringify(offers),expiresAt:new Date('2099-01-01')},
    ]);
    const filters=libraryQuery.parse({shelf:'watchlist',providers:String(source.availability[0]!.providerId)});
    expect(await library.page('a','RO',[],filters)).toMatchObject({items:[],unavailable:1,total:1});
    expect(getTitle).toHaveBeenCalledTimes(1);
    await db.update(schema.tmdbCache).set({expiresAt:new Date('2099-01-01')})
      .where(eq(schema.tmdbCache.cacheKey,'availability:v2:movie:42:RO'));
    expect(await library.page('a','RO',[],filters)).toMatchObject({items:[{id:42,availabilityStatus:'reported'}],unavailable:0});
    expect(getTitle).toHaveBeenCalledTimes(1);
  }finally{client.close();}
});

it('bounds missing lookups and reports a provider failure without skipping later saved matches',async()=>{
  const {client,db}=await setup();
  let active=0,peak=0,outage=true;
  const catalog=Object.assign(new FixtureTmdbRepository(),{getTitle:vi.fn(async(_type:string,id:number)=>{
    peak=Math.max(peak,++active);
    await Promise.resolve();
    active--;
    if(id===11&&outage)throw new Error('Temporary outage');
    return {...fixtureCatalog[0]!,id,genres:['Drama']};
  })});
  const service=new LibraryService(catalog,db);
  try{
    await db.insert(schema.watchlist).values(Array.from({length:12},(_,i)=>({
      userId:'a',tmdbId:i+1,mediaType:'movie' as const,titleSnapshot:`Saved ${i+1}`,
    })));
    const get=(cursor?:string)=>service.page('a','RO',[],libraryQuery.parse({shelf:'watchlist',genre:'Drama',cursor}));
    const first=await get();
    expect(catalog.getTitle).toHaveBeenCalledTimes(8);
    expect(first.items.map(item=>item.id)).toEqual([12,10,9,8,7,6,5]);
    expect(first).toMatchObject({total:12,hasMore:true,unavailable:1});
    const last=await get(first.nextCursor!);
    expect(last.items.map(item=>item.id)).toEqual([4,3,2,1]);
    expect(last.hasMore).toBe(false);
    expect(peak).toBeLessThanOrEqual(4);
    expect(catalog.getTitle).toHaveBeenCalledTimes(12);
    outage=false;
    expect((await get()).items.map(item=>item.id)).toContain(11);
    expect(await db.$count(schema.watchlist)).toBe(12);
  }finally{client.close();}
});
