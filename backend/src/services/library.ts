import {and,desc,eq,gt,inArray,sql} from 'drizzle-orm';
import {alias} from 'drizzle-orm/sqlite-core';
import {z} from 'zod';
import {getDatabase,type NexDatabase} from '../db/client.js';
import {tmdbCache,watchHistory,watchlist} from '../db/schema.js';
import {contentItemSchema,isStreamingAccess,mediaTypeSchema,type ContentItem} from '../domain/types.js';
import type {TmdbRepository} from '../repositories/tmdb-repository.js';

const pageCursor=z.tuple([z.number().int().nonnegative(),mediaTypeSchema,z.number().int().positive()]);
export const libraryQuery=z.object({
  shelf:z.enum(['seen','watchlist']),
  type:z.enum(['any','movie','series']).default('any'),
  q:z.string().trim().max(120).default(''),
  genre:z.string().trim().min(1).max(40).optional(),
  min:z.coerce.number().int().positive().max(1500).optional(),
  max:z.coerce.number().int().positive().max(1500).optional(),
  providers:z.string().max(330).regex(/^([1-9]\d{0,8}(,[1-9]\d{0,8}){0,29})?$/).optional()
    .transform(value=>value===undefined?undefined:value?value.split(',').map(Number):[]),
  cursor:z.string().max(96).optional().transform((value,ctx)=>{
    if(!value)return undefined;
    try {return pageCursor.parse(JSON.parse(Buffer.from(value,'base64url').toString('utf8')));}
    catch {
      ctx.addIssue({code:'custom',message:'Invalid library cursor.'});
      return z.NEVER;
    }
  }),
  limit:z.coerce.number().int().min(1).max(20).default(20),
}).refine(value=>!value.min||!value.max||value.min<=value.max,{message:'Invalid runtime range.'});

type Filters=z.output<typeof libraryQuery>;
type Cursor=z.output<typeof pageCursor>;
const catalogBatchSize=8;
const candidateBatchSize=96;
const regionalSchema=contentItemSchema.pick({availability:true,availabilityLink:true});
const genreTraits=z.array(z.object({dimension:z.string(),key:z.string()}));

function cached<T>(schema:z.ZodType<T>,raw:string|null):T|undefined {
  if(!raw)return undefined;
  try {return schema.parse(JSON.parse(raw));}
  catch {return undefined;}
}

function match(
  filters:Filters,titleSnapshot:string,genres:string[],item:ContentItem|undefined,
  offers:ContentItem['availability']|undefined,
):boolean|undefined {
  let unknown=false;
  if(filters.q){
    const text=filters.q.toLowerCase();
    const matches=[titleSnapshot,item?.title,item?.originalTitle].some(title=>title?.toLowerCase().includes(text));
    if(!matches&&item)return false;
    if(!matches)unknown=true;
  }
  if(filters.genre){
    const facts=item?.genres??genres;
    if(!facts.some(genre=>genre.toLowerCase()===filters.genre!.toLowerCase())){
      if(item||genres.length)return false;
      unknown=true;
    }
  }
  if(filters.min||filters.max){
    if(!item)unknown=true;
    else if(item.runtimeMinutes===null||(filters.min&&item.runtimeMinutes<filters.min)||
      (filters.max&&item.runtimeMinutes>filters.max))return false;
  }
  if(filters.providers){
    if(!filters.providers.length)return false;
    if(offers===undefined)unknown=true;
    else if(!offers.some(offer=>filters.providers!.includes(offer.providerId)&&isStreamingAccess(offer.access)))return false;
  }
  return unknown?undefined:true;
}

export class LibraryService {
  constructor(private readonly catalog:TmdbRepository,private readonly db:NexDatabase=getDatabase()){}

  async page(userId:string,country:string,ownedProviders:number[],filters:Filters){
    const table=filters.shelf==='seen'?watchHistory:watchlist;
    const at=filters.shelf==='seen'?watchHistory.watchedAt:watchlist.createdAt;
    const title=alias(tmdbCache,'library_title');
    const offers=alias(tmdbCache,'library_offers');
    const cacheSuffix=sql`${table.mediaType} || ':' || ${table.tmdbId} || ':' || ${country}`;
    const owner=and(eq(table.userId,userId),inArray(table.mediaType,['movie','series']));
    const type=filters.min||filters.max?'movie':filters.type;
    const cursor=filters.cursor;
    const now=new Date();
    const [rows,total]=await Promise.all([
      this.db.select({
        at,type:table.mediaType,id:table.tmdbId,titleSnapshot:table.titleSnapshot,posterUrl:table.posterPath,
        traits:table.traitsJson,metadata:title.payloadJson,offers:offers.payloadJson,
      }).from(table)
        .leftJoin(title,and(eq(title.cacheKey,sql`'title:' || ${cacheSuffix}`),gt(title.expiresAt,now)))
        .leftJoin(offers,and(eq(offers.cacheKey,sql`'availability:v2:' || ${cacheSuffix}`),gt(offers.expiresAt,now)))
        .where(and(owner,type==='any'?undefined:eq(table.mediaType,type),
          (filters.type==='series'&&(filters.min||filters.max))?sql`false`:undefined,
          cursor?sql`(${at},${table.mediaType},${table.tmdbId}) < (${cursor[0]},${cursor[1]},${cursor[2]})`:undefined))
        .orderBy(desc(at),desc(table.mediaType),desc(table.tmdbId))
        .limit(candidateBatchSize+1),
      cursor?Promise.resolve(undefined):this.db.$count(table,owner),
    ]);

    const items:Array<Partial<ContentItem>&Pick<ContentItem,'id'|'mediaType'|'title'>&{metadataOnly:true}>=[];
    let remainingLookups=catalogBatchSize;
    let remainingArtwork=4;
    let unavailable=0,position=0;
    const candidates=rows.slice(0,candidateBatchSize).flatMap(row=>{
      if(row.type==='episode')return [];
      const metadata=cached(contentItemSchema,row.metadata);
      const item=metadata?.id===row.id&&metadata.mediaType===row.type?metadata:undefined;
      const regional=cached(regionalSchema,row.offers);
      const genres=(cached(genreTraits,row.traits)??[]).filter(trait=>trait.dimension==='genre').map(trait=>trait.key);
      const decision=match(filters,row.titleSnapshot,genres,item,regional?.availability);
      return [{row,type:row.type,item,regional,genres,decision}];
    });

    while(position<candidates.length&&items.length<filters.limit){
      const batch:Array<Promise<{item:ContentItem|undefined;canMatch:boolean;unavailable:boolean}>>=[];
      const first=position;
      while(batch.length<4&&batch.length<filters.limit-items.length&&position<candidates.length){
        const candidate=candidates[position]!;
        const needsFacts=candidate.decision===undefined;
        if(needsFacts&&remainingLookups===0)break;
        const needsArtwork=candidate.decision===true&&!candidate.item&&!candidate.row.posterUrl&&
          remainingArtwork>0&&remainingLookups>0;
        position++;
        if(!needsFacts&&!needsArtwork){
          batch.push(Promise.resolve({item:candidate.item,canMatch:candidate.decision===true,unavailable:false}));
          continue;
        }
        remainingLookups--;
        if(needsArtwork)remainingArtwork--;
        batch.push(this.catalog.getTitle(candidate.type,candidate.row.id,country,ownedProviders).then(item=>{
          const knownOffers=candidate.regional?.availability??(item?.availabilityStatus==='unavailable'?undefined:item?.availability);
          const decision=match(filters,candidate.row.titleSnapshot,candidate.genres,item??undefined,knownOffers);
          return {item:item??undefined,canMatch:decision===true||needsArtwork,unavailable:needsFacts&&decision===undefined};
        }).catch(()=>({item:undefined,canMatch:needsArtwork,unavailable:needsFacts})));
      }
      if(!batch.length)break;
      const results=await Promise.all(batch);
      for(const [index,result] of results.entries()){
        if(result.unavailable)unavailable++;
        if(!result.canMatch)continue;
        const {row,type,regional,genres,item:cachedItem}=candidates[first+index]!;
        const live=result.item!==cachedItem?result.item:undefined;
        const knownOffers=regional?.availability??(live?.availabilityStatus!=='unavailable'?live?.availability:undefined);
        const availability=(knownOffers??[])
          .map(offer=>({...offer,owned:ownedProviders.includes(offer.providerId)}));
        items.push({
          ...result.item,id:row.id,mediaType:type,title:result.item?.title??row.titleSnapshot,
          genres:result.item?.genres??genres,posterUrl:result.item?.posterUrl??row.posterUrl,
          availability,availabilityStatus:knownOffers?'reported':'unavailable',
          availabilityLink:regional?.availabilityLink??live?.availabilityLink,
          metadataOnly:true,
        });
      }
    }
    const hasMore=rows.length>candidateBatchSize||candidates.slice(position).some(candidate=>candidate.decision!==false);
    const last=candidates[position-1];
    const nextCursor=hasMore&&last
      ?Buffer.from(JSON.stringify([+last.row.at,last.type,last.row.id] satisfies Cursor)).toString('base64url')
      :null;
    return {items,total,hasMore,nextCursor,unavailable};
  }
}
