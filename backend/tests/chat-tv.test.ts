import {expect,it,vi} from 'vitest';
import {requestedTvScope,tvFollowup} from '../src/services/chat-tv.js';
import {chatCapabilityReply} from '../src/services/chat-help.js';
import {isPersistentPreference} from '../src/services/intent.js';
import {ChatTvGuide} from '../src/services/chat-tv-guide.js';
import type {AiService} from '../src/services/ai.js';
import type {EpgService} from '../src/services/epg/service.js';
import type {UserRepository} from '../src/repositories/user-repository.js';
import type {TmdbRepository} from '../src/repositories/tmdb-repository.js';
const channels=[{id:'pro',name:'Pro TV'},{id:'prohd',name:'Pro TV HD'},{id:'int',name:'Pro TV International'},{id:'antena',name:'Antena 1'}];
const now=new Date('2026-09-29T09:00:00Z');
it('recognizes bounded follow-ups without swallowing unrelated movie titles or actions',()=>{
 for(const text of ['after Observator what will be','what is after Observator?','and after Observator?','după Observator ce urmează?'])expect(tvFollowup(text)).toBe('observator');
 for(const text of ['and after that?','what comes next?','ce urmează?'])expect(tvFollowup(text)).toBe('');
 for(const text of ['Recommend The Day After Tomorrow','Add After to my watchlist','What is on ProTV tomorrow at 8pm?'])expect(tvFollowup(text)).toBeNull();
});
it('resolves ProTV at 8pm to only that channel and the exact Romania instant',()=>{
 const s=requestedTvScope('what is today at 8pm on protv',channels,'Europe/Bucharest',now)!;
 expect(s).toMatchObject({channelIds:['pro','prohd'],start:new Date('2026-09-29T17:00:00Z'),end:new Date('2026-09-29T17:00:00.001Z')});
});
it('resolves spaced names, Romanian wording, tomorrow and winter timezone',()=>{
 expect(requestedTvScope('Ce este maine la 20:00 pe Pro TV?',channels,'Europe/Bucharest',now)).toMatchObject({channelIds:['pro','prohd'],start:new Date('2026-09-30T17:00:00Z')});
 expect(requestedTvScope('What is on Antena 1 on 2026-12-01 at 8pm?',channels,'Europe/Bucharest',now)).toMatchObject({channelIds:['antena'],start:new Date('2026-12-01T18:00:00Z')});
});
it('uses the selected guide calendar even when the profile clock is in another zone',async()=>{
 vi.useFakeTimers({toFake:['Date']});
 vi.setSystemTime(new Date('2026-10-24T23:15:00Z'));
 try {
  const users={
   getRecommendationState:async()=>({country:'RO',timezone:'America/Los_Angeles'}),
   getSessionContext:async()=>({}),
   recentConversationMessages:async()=>[],
   setSessionContext:vi.fn(),
  } as unknown as UserRepository;
  const listWindow=vi.fn().mockResolvedValue([{
   id:'show',title:'Late film',channel:channels[0],
   startAt:new Date('2026-10-24T23:30:00Z'),endAt:new Date('2026-10-25T01:00:00Z'),
  }]);
  const epg={chatChannels:async()=>channels,listWindow} as unknown as EpgService;
  const guide=new ChatTvGuide(users,{} as TmdbRepository,{} as AiService,epg);
  const blocks=await guide.handle('viewer','session','What is on Pro TV at 02:30?',false,{
   mode:'schedule',pagination:'first_page',country:null,channelIds:['pro'],window:'live',
   date:'2026-10-25',time:'02:30',anchorId:null,title:null,year:null,goal:'',clarification:null,
  });
  expect(listWindow).toHaveBeenCalledWith(
   new Date('2026-10-24T23:30:00Z'),new Date('2026-10-24T23:30:00.001Z'),'RO','viewer',{channelId:'pro',limit:5000},
  );
  expect(blocks[1]).toMatchObject({type:'tv_carousel',items:[{id:'show',country:'RO'}]});
 } finally {
  vi.useRealTimers();
 }
});
it('does not silently guess an unknown channel, ambiguous clock or invalid date',()=>{
 for(const message of ['What is today at 8pm on MissingTV?','What is on ProTV at 8?','What is on ProTV at 25:00?','What is on ProTV on 2026-02-31?','What is on ProTV at eight tonight?','What is on ProTV on Friday at 8pm?']) expect(requestedTvScope(message,channels,'Europe/Bucharest',now)).toHaveProperty('error');
 expect(requestedTvScope('Recommend something on Netflix',channels,'Europe/Bucharest',now)).toBeNull();
 expect(requestedTvScope('I want a live-action movie',channels,'Europe/Bucharest',now)).toBeNull();
});
it('capability questions are factual and cannot become taste mutations',()=>{
 expect(chatCapabilityReply('if i tell you in here what i like and what not will you be able to change my taste?')).toContain('Yes.');
 expect(chatCapabilityReply('Can you recommend something for my taste?')).toBeNull();
 expect(isPersistentPreference('If I like horror, could I tell you?')).toBe(false);
 expect(isPersistentPreference('I like underdog stories but dislike gore')).toBe(true);
 expect(isPersistentPreference('I like a thriller tonight')).toBe(false);
 for(const phrase of ["I don't like Korean movies",'I dont like Korean series','I do not enjoy gore','I don’t like musicals'])expect(isPersistentPreference(phrase)).toBe(true);
 for(const phrase of ["I don't like horror tonight","If I don't like horror, can you update my taste?"])expect(isPersistentPreference(phrase)).toBe(false);
});
