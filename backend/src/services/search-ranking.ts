import type {ContentItem} from '../domain/types.js';
export const normalizeSearch=(s:string)=>s.normalize('NFKD').replace(/[\u0300-\u036f]/g,'').normalize('NFC').toLowerCase().replace(/[^\p{L}\p{N}\p{M}]+/gu,' ').trim();
function distance(a:string,b:string){
 let prev=Array.from({length:b.length+1},(_,i)=>i);
 for(let i=1;i<=a.length;i++){const row=[i];for(let j=1;j<=b.length;j++)row[j]=Math.min(row[j-1]!+1,prev[j]!+1,prev[j-1]!+(a[i-1]===b[j-1]?0:1));prev=row;}
 return prev[b.length]!;
}
export function titleRelevance(query:string,title:string):number{
 const q=normalizeSearch(query),t=normalizeSearch(title);if(!q||!t)return 0;
 if(q===t)return 1;
 const tokens=q.split(' '),words=t.split(' ');
 if(tokens.every(k=>words.includes(k)))return .94;
 if(t.includes(q))return .88;
 if(q.length<5||t.length>180||Math.abs(t.length-q.length)>Math.max(3,q.length*.2))return 0;
 const similarity=1-distance(q,t)/Math.max(q.length,t.length);
 return similarity>=.8?similarity*.85:0;
}
export function searchRelevance(query: string, item: ContentItem, aliases: readonly string[] = []): number {
 const score = Math.max(titleRelevance(query, item.title), titleRelevance(query, item.originalTitle ?? ''));
 const normalized = normalizeSearch(query);
 return score < 1 && normalized && aliases.some(alias => normalizeSearch(alias) === normalized) ? .97 : score;
}

export function rankSearch(
 query: string, items: ContentItem[], aliasesFor: (item: ContentItem) => readonly string[] = () => [],
): ContentItem[] {
 // A verified alternate name can identify the intended film just as well as
 // its display name. Resolve literal-name collisions by audience evidence.
 return items.map(item => ({ item, score: searchRelevance(query, item, aliasesFor(item)) }))
  .sort((a, b) => {
    if (a.score >= .97 && b.score >= .97) {
      const votes = (b.item.voteCount ?? 0) - (a.item.voteCount ?? 0);
      if (votes) return votes;
    }
    return b.score - a.score;
  }).map(row => row.item);
}
