import {releaseDate,type Release} from './releases.js';
import type {MediaType} from './types.js';

const dates=new Intl.DateTimeFormat('en-GB',{day:'numeric',month:'long',year:'numeric',timeZone:'UTC'});
const regions=new Intl.DisplayNames(['en'],{type:'region',fallback:'none'});

function notice(kind:Release['kind'],day:string,country:string,season:number|null,reissue=false) {
  const date=releaseDate(day);
  if(!date)return undefined;
  const label=dates.format(new Date(`${date}T00:00:00Z`));
  const countryName=kind==='season'||!/^[A-Z]{2}$/.test(country)?null:regions.of(country)??null;
  const location=countryName?` in ${countryName}`:'';
  const body=kind==='season'
    ?`Season ${season} premiered on ${label}.`
    :kind==='digital'
      ?`Digital release${location} on ${label}.`
      :`${reissue?'Back in cinemas':'In cinemas'}${location} from ${label}.`;
  return {body,release:{kind,date,countryName,season,reissue}};
}

export function newReleaseNotice(event:Release,country:string) {
  const formatted=event.date&&notice(event.kind,event.date,country,event.season,event.reissue);
  if(!formatted)throw new Error('INVALID_RELEASE_NOTIFICATION_DATE');
  return formatted;
}

export function savedReleaseNotice(row:{eventKey:string;releaseDate:string;country:string;mediaType:MediaType}) {
  // These are persisted event identifiers. Unknown legacy records retain
  // their saved text without inferring any facts from the notification body.
  const [kind,market,qualifier,runDate,...rest]=row.eventKey.split(':');
  if(row.mediaType==='series'&&kind==='season'&&market&&/^[1-9]\d*$/.test(market)&&qualifier===undefined){
    const season=Number(market);
    if(Number.isSafeInteger(season))return notice('season',row.releaseDate,row.country,season);
  }
  if(row.mediaType==='movie'&&market===row.country){
    if(kind==='digital'&&qualifier===undefined)return notice('digital',row.releaseDate,row.country,null);
    if(kind==='cinema'&&(qualifier===undefined||
      (qualifier==='reissue'&&runDate&&releaseDate(runDate)===runDate&&!rest.length))){
      return notice('cinema',row.releaseDate,row.country,null,qualifier==='reissue');
    }
  }
  return undefined;
}
