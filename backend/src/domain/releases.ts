import { z } from 'zod';

// Release dates are calendar dates, not midnight instants to shift by timezone.
export function releaseDate(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const date = value.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return null;
  const parsed = new Date(`${date}T12:00:00Z`);
  return Number.isFinite(+parsed) && parsed.toISOString().slice(0, 10) === date ? date : null;
}
export function calendarDay(now = new Date(), timezone = 'Europe/Bucharest'): string {
  return new Intl.DateTimeFormat('en-CA', {timeZone: timezone, year:'numeric',month:'2-digit',day:'2-digit'}).format(now);
}
export type Release = {key:string; kind:'cinema'|'digital'|'season'; date:string|null; season:number|null; country:string|null;source?:'cinema_listing';sourceUrl?:string;alertEligible?:boolean;reissue?:boolean};
export type ReleaseInfo = {title:string; releases:Release[];cinema?:import('./cinema.js').CinemaInfo};
export function cinemaDateKind(originalDate:string|null,runDate:string|null):'initial'|'reissue'|'unknown' {
  if(!originalDate||!runDate)return 'unknown';
  // A large gap marks a later run when the local premiere date is known.
  return Date.parse(runDate)-Date.parse(originalDate)>365*86400000?'reissue':'initial';
}
const movieDates = z.object({results:z.array(z.object({iso_3166_1:z.string(),release_dates:z.array(z.object({type:z.number(),release_date:z.string(),note:z.string().nullish()}))})).default([])});
export function nextCinemaDate(raw:unknown,country:string,afterDay:string):string|null {
  const rows=movieDates.parse(raw).results.find(r=>r.iso_3166_1===country)?.release_dates??[];
  return rows.filter(r=>[2,3].includes(r.type)).map(r=>releaseDate(r.release_date)).filter((d):d is string=>!!d&&d>afterDay).sort()[0]??null;
}
export function movieReleases(raw:unknown,country:string):Release[] {
  const parsed=movieDates.parse(raw);
  const rows=parsed.results.find(r=>r.iso_3166_1===country)?.release_dates??[];
  return (['cinema','digital'] as const).flatMap(kind=>{
    const dated=rows.filter(r=>kind==='cinema'?[2,3].includes(r.type):r.type===4)
      .flatMap(r=>{const date=releaseDate(r.release_date);return date?[{date,type:r.type,note:r.note}]:[];})
      .sort((a,b)=>a.date.localeCompare(b.date));
    const initial=dated[0]?.date;
    if(!initial)return [];
    const premiere:Release={key:`${kind}:${country}`,kind,date:initial,season:null,country};
    if(kind==='digital')return [premiere];
    // Platform metadata lists previews and opening-week variants separately.
    // Require a marked return or a clearly separate wide run in this country.
    const returns=new Set<string>();
    let lastRun=initial;
    for(const row of dated){
      if(row.date<=initial)continue;
      const marked=/\bre[-\s]?(?:release|issue)\b/i.test(row.note??'');
      if(marked||(row.type===3&&cinemaDateKind(lastRun,row.date)==='reissue')){
        returns.add(row.date);
        lastRun=row.date;
      }
    }
    return [premiere,...[...returns].map(date=>({
      key:`cinema:${country}:reissue:${date}`,kind,date,season:null,country,reissue:true,
    }))];
  });
}
export function seriesReleases(raw:unknown):Release[] {
  const parsed=z.object({seasons:z.array(z.object({season_number:z.number().int().nonnegative(),air_date:z.string().nullable().optional()})).default([])}).parse(raw);
  return parsed.seasons.filter(s=>s.season_number>0).map(s=>({key:`season:${s.season_number}`,kind:'season',date:releaseDate(s.air_date),season:s.season_number,country:null}));
}
