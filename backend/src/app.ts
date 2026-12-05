import { timingSafeEqual, randomUUID } from "node:crypto";
import {streamSSE} from 'hono/streaming';
import {waitUntil} from '@vercel/functions';
import {ChatRequestRepository} from './repositories/chat-request-repository.js';
import { Hono } from "hono";
import { cors } from "hono/cors";
import { bodyLimit } from "hono/body-limit";
import { createMiddleware } from "hono/factory";
import { HTTPException } from "hono/http-exception";
import { z, ZodError } from "zod";
import { auth, type AuthSession } from "./auth.js";
import { getConfig } from "./config.js";
import { createTmdbRepository } from "./repositories/tmdb-repository.js";
import { filmographyCoStars, filmographyQuerySchema, personId } from "./domain/people.js";
import { UserRepository } from "./repositories/user-repository.js";
import { AiService } from "./services/ai.js";
import {TasteSummary} from './services/taste-summary.js';
import { ChatService } from "./services/chat.js";
import { EpgService } from "./services/epg/service.js";
import {EpgDemand} from './services/epg/demand.js';
import {prepareCountry} from './services/epg/prepare.js';
import { detectSearchIntent } from "./services/intent.js";
import { providerEditions } from "./services/provider-editions.js";
import { rankCandidates } from "./services/recommendation.js";
import { generateCandidates } from "./services/candidates.js";
import { discoverHome, discoveryShelves } from "./services/discovery.js";
import {homeWindow,compactHomeRows} from './services/home-delivery.js';
import { pickTitle } from "./services/pick.js";
import { personalizationFor } from './services/personalization.js';
import { catalogFilterSchema, filteredCatalog } from "./services/filtered-catalog.js";
import {LibraryService,libraryQuery} from './services/library.js';
import { createEpgProvider } from "./services/epg/provider.js";
import { getDatabase } from "./db/client.js";
import {calendarDay} from './domain/releases.js';
import {ReleaseTracking,movieAlerts} from './services/release-tracking.js';
import {
  chatBodySchema, feedbackBodySchema, onboardingBodySchema, recommendBodySchema, reminderBodySchema, searchQuerySchema,
  settingsBodySchema, surpriseBodySchema, tasteBodySchema, titleActionSchema, titleParamsSchema,
} from "./http/schemas.js";

type Env = { Variables: { authSession: AuthSession } };
const app = new Hono<Env>();
const config = getConfig();
const users = new UserRepository();
const catalog = createTmdbRepository();
const library = new LibraryService(catalog);
const ai = new AiService();
const epg = new EpgService();
const releases = new ReleaseTracking(catalog);
// Same-model combined planning passed the live comparison and continuation QA.
// The separate path remains available to the comparison harness.
const chat = new ChatService(users, catalog, ai, epg, {combinedPlanner:true,deferMemory:work=>{
  // Tests await work for deterministic accounting. Deployed replies do not wait
  // for occasional compaction; Vercel keeps that bounded task alive afterwards.
  if(process.env.NODE_ENV==='test')return work;
  if(process.env.VERCEL==='1')waitUntil(work);
}});
const personalizer = personalizationFor(users,catalog);
app.use("/api/*",bodyLimit({maxSize:128*1024,onError:(c)=>c.json({error:{code:"REQUEST_TOO_LARGE",message:"Request is too large."}},413)}));

app.use("/api/*", cors({ origin: (origin) => config.ALLOWED_ORIGINS.split(",").includes(origin) ? origin : config.ALLOWED_ORIGINS.split(",")[0]!, allowHeaders: ["Content-Type", "Authorization", "X-Nex-Invite"], exposeHeaders: ["Set-Auth-Token"], credentials: true }));

app.onError((error, c) => {
  if (error instanceof HTTPException) return c.json({ error: { code: error.status === 401 ? "UNAUTHORIZED" : "REQUEST_FAILED", message: error.message } }, error.status);
  if (error instanceof ZodError) return c.json({ error: { code: "VALIDATION_ERROR", message: "The request was invalid.", details: error.issues.map((issue) => ({ path: issue.path.join("."), message: issue.message })) } }, 400);
  const code = error instanceof Error && /^[A-Z][A-Z0-9_]+$/.test(error.message) ? error.message : "INTERNAL_ERROR";
  return c.json({ error: { code, message: code === "INTERNAL_ERROR" ? "Nex could not complete the request." : code.replaceAll("_", " ").toLowerCase() } }, code.endsWith("NOT_FOUND") ? 404 : ["REMINDERS_DISABLED","REMINDER_TIME_PASSED"].includes(code) ? 409 : 500);
});

app.get("/api/health", (c) => c.json({ status: "ok", service: "nex-api", version: "0.1.0", integrations: { database: config.TURSO_DATABASE_URL.startsWith("file:") ? "local" : "turso", catalog: catalog.mode, ai: ai.mode, epg: config.EPG_SOURCE_TYPE } }));

app.all("/api/auth/*", async (c) => {
  let request = c.req.raw;
  if (request.method === "POST" && new URL(request.url).pathname.endsWith("/sign-up/email")) {
    const body = await request.clone().json().catch(() => ({})) as Record<string, unknown>;
    const headerInvite = request.headers.get("x-nex-invite");
    const invite = typeof body.inviteCode === "string" ? body.inviteCode : headerInvite;
    if (!invite || !safeSecretEqual(invite, config.NEX_INVITE_CODE)) return c.json({ error: { code: "INVALID_INVITE", message: "A valid private invite is required." } }, 403);
    const { inviteCode: _, ...authBody } = body;
    void _;
    const headers = new Headers(request.headers); headers.delete("content-length");
    request = new Request(request.url, { method: request.method, headers, body: JSON.stringify(authBody) });
  }
  return auth.handler(request);
});

const requireAuth = createMiddleware<Env>(async (c, next) => {
  c.header("Cache-Control","private, no-store");
  const authSession = await auth.api.getSession({ headers: c.req.raw.headers });
  if (!authSession) throw new HTTPException(401, { message: "Authentication required." });
  c.set("authSession", authSession);
  await next();
});

app.use("/api/search", requireAuth);
app.use("/api/people/*", requireAuth);
app.use("/api/title/*", requireAuth);
app.use("/api/providers", requireAuth);
app.use("/api/tv/*", requireAuth);
app.use("/api/recommend", requireAuth);
app.use("/api/discovery", requireAuth);
app.use("/api/catalog", requireAuth);
app.use('/api/upcoming',requireAuth);
app.use("/api/surprise", requireAuth);
app.use("/api/onboarding/*", requireAuth);
app.use("/api/chat", requireAuth);
app.use("/api/me/*", requireAuth);

app.get("/api/providers", async (c) => {
  const {profile} = await users.getSettings(c.get("authSession").user.id);
  const region=z.enum(["RO","BG","GB","ES","FR","CH","IT","DE","MD"]).optional().parse(c.req.query("country"));
  return c.json({ data: await catalog.getProviders(region??profile.country), source: catalog.mode });
});

app.get('/api/upcoming',async c=>{
  const page=z.coerce.number().int().min(1).max(500).default(1).parse(c.req.query('page'));
  const {profile}=await users.getSettings(c.get('authSession').user.id);
  const day=calendarDay(new Date(),profile.country==='RO'?'Europe/Bucharest':profile.timezone);
  const result=await catalog.upcoming?.(profile.country,day,page)??{items:[],hasMore:false};
  return c.json({data:result.items,meta:{page,hasMore:result.hasMore,country:profile.country,day}});
});
app.get('/api/title/:mediaType/:tmdbId/releases',async c=>{
  const p=titleParamsSchema.parse(c.req.param());const userId=c.get('authSession').user.id;
  const {profile}=await users.getSettings(userId);
  const [info,subscriptions]=await Promise.all([
    catalog.releases?.(p.mediaType,p.tmdbId,profile.country),
    releases.listForTitle(userId,p.mediaType,p.tmdbId,profile.country),
  ]);
  const day=calendarDay(new Date(),profile.timezone);
  const alerts=p.mediaType==='movie'?movieAlerts(info,subscriptions,day):undefined;
  return c.json({data:{...info,country:profile.country,day,alerts,subscriptions:subscriptions.map(s=>({
    kind:s.kind,enabled:alerts?.find(alert=>alert.kind===s.kind)?.enabled??s.enabled,
  }))}});
});
app.get('/api/me/release-settings',async c=>c.json({data:await releases.settings(c.get('authSession').user.id)}));
app.post('/api/me/release-settings',async c=>{
  const body=z.object({followSeenSeries:z.boolean()}).strict().parse(await c.req.json());
  await releases.setAuto(c.get('authSession').user.id,body.followSeenSeries);return c.json({data:body});
});
app.post('/api/me/release-subscriptions',async c=>{
  const body=z.object({mediaType:z.enum(['movie','series']),tmdbId:z.number().int().positive(),kind:z.enum(['cinema','digital','season']),enabled:z.boolean()}).strict().refine(b=>(b.mediaType==='series')===(b.kind==='season')).parse(await c.req.json());
  const userId=c.get('authSession').user.id;const {profile}=await users.getSettings(userId);
  try{
    await releases.follow(userId,body.mediaType,body.tmdbId,body.kind,profile.country,body.enabled);
  }catch(error){
    if(error instanceof Error&&error.message==='RELEASE_ALREADY_DELIVERED')throw new HTTPException(409,{message:'This release alert has already been delivered.'});
    if(error instanceof Error&&error.message==='RELEASE_FOLLOW_CONFLICT')throw new HTTPException(409,{message:'Refresh the release details and check that you have fewer than 200 active alerts.'});
    throw error;
  }
  return c.json({data:{enabled:body.enabled}});
});
app.get('/api/me/notifications',async c=>{
  const input=z.object({offset:z.coerce.number().int().min(0).max(100000).default(0),pending:z.enum(['true','false']).default('false')}).parse(c.req.query());
  const userId=c.get('authSession').user.id;const {profile}=await users.getSettings(userId);
  return c.json({data:await releases.inbox(userId,profile.country,input.offset,input.pending==='true')});
});
app.post('/api/me/notifications/ack',async c=>{
  const input=z.object({ids:z.array(z.string().uuid()).min(1).max(30),kind:z.enum(['read','popup'])}).strict().parse(await c.req.json());
  await releases.acknowledge(c.get('authSession').user.id,input.ids,input.kind);return c.body(null,204);
});
app.get('/api/tv/programmes/:id',async c=>{
  const id=z.string().min(1).max(200).parse(c.req.param('id'));
  const {profile}=await users.getSettings(c.get('authSession').user.id);
  return c.json({data:await epg.programmeDetails(id,profile.country)});
});

app.get("/api/search", async (c) => {
  const { q, page } = searchQuerySchema.parse(c.req.query());
  const userId = c.get("authSession").user.id;
  if (["onboarding","title"].includes(c.req.query("mode")??'')) {
    const {profile} = await users.getSettings(userId);
    const options = {query:q,region:profile.country,page,summaryOnly:true};
    const {items, hasMore} = catalog.searchPage
      ? await catalog.searchPage(options)
      : {items: await catalog.search(options), hasMore: false};
    return c.json({data:items.map(i=>({...i,metadataOnly:true})),meta:{page,hasMore:hasMore&&page<100,source:catalog.mode}});
  }
  const state = await users.getRecommendationState(userId);
  const intent = detectSearchIntent(q);
  if(c.req.query("mode")==="title") { intent.intent="TITLE_LOOKUP";intent.availabilityScope="all_providers";intent.query=q; }
  const results = intent.intent === "DISCOVERY"
    ? await (async()=>{const pool=await generateCandidates(catalog,state,intent);const personal=await personalizer.prepare(pool,state,userId,intent);return rankCandidates(pool,intent,{...state,...personal,viewerIds:[userId],temporaryMoods:intent.moods}).map(r=>r.item);})()
    : await catalog.search({ query: intent.query, region: state.country, page });
  const ownedResults = results.map(item=>({...item,availability:item.availability.map(a=>({...a,owned:state.ownedProviderIds.includes(a.providerId)}))}));
  return c.json({ data: ownedResults, meta: { intent: intent.intent, availabilityScope: intent.availabilityScope, page, source: catalog.mode } });
});

app.get("/api/people/search", async c => {
  const {q, page} = z.object({
    q: z.string().trim().min(2).max(120),
    page: z.coerce.number().int().min(1).max(500).default(1),
  }).parse(c.req.query());
  const result = await catalog.searchPeople?.(q, page);
  return c.json({data: result?.people ?? [], meta: {page, hasMore: result?.hasMore ?? false}});
});
app.get("/api/people/:id/filmography", async c => {
  const id = personId.parse(c.req.param("id"));
  const query = filmographyQuerySchema.parse(c.req.query());
  if (filmographyCoStars(query).includes(id)) throw new HTTPException(400, {message: "Choose a different co-star."});
  const result = await catalog.filmography?.(id, query);
  if (!result) throw new HTTPException(404, {message: "Person not found."});
  return c.json({data: result});
});
app.get("/api/title/:mediaType/:tmdbId/cast", async c => {
  const {mediaType, tmdbId} = titleParamsSchema.parse(c.req.param());
  return c.json({data: await catalog.castCredits?.(mediaType, tmdbId) ?? []});
});

app.get("/api/title/:mediaType/:tmdbId", async (c) => {
  const params = titleParamsSchema.parse(c.req.param());
  const state = await users.getRecommendationState(c.get("authSession").user.id);
  const item = await catalog.getTitle(params.mediaType, params.tmdbId, state.country, state.ownedProviderIds);
  if (!item) throw new HTTPException(404, { message: "Title not found." });
  const providerEdition = providerEditions.find(edition =>
    edition.key === `${item.mediaType}:${item.id}` && edition.region === state.country);
  return c.json({ data: {...item, providerEdition} });
});

app.get("/api/title/:mediaType/:tmdbId/extras", async c=>{
  const p=titleParamsSchema.parse(c.req.param());
  return c.json({data:await catalog.extras?.(p.mediaType,p.tmdbId)??{videos:[],seasons:[]}});
});
app.get("/api/title/series/:tmdbId/seasons/:season", async c=>{
  const id=z.coerce.number().int().positive().parse(c.req.param("tmdbId"));
  const season=z.coerce.number().int().min(0).max(1000).parse(c.req.param("season"));
  return c.json({data:await catalog.season?.(id,season)??{videos:[],episodes:[]}});
});
app.get("/api/title/:mediaType/:tmdbId/broadcasts", async c=>{
  const params=titleParamsSchema.parse(c.req.param());
  const {profile}=await users.getSettings(c.get("authSession").user.id);
  const item=await catalog.getTitle(params.mediaType,params.tmdbId,profile.country);
  if(!item)throw new HTTPException(404,{message:"Title not found."});
  c.header("Cache-Control","private, no-store");
  const now = new Date();
  return c.json({data:await epg.broadcastsForTitle(item,profile.country,now), meta:{serverNow:now.toISOString()}});
});

app.on(['GET','POST'],"/api/discovery", async c => {
  const userId=c.get("authSession").user.id;
  const {batch:rawBatch,plan:rawPlan,seen:rawSeen,firstRows:rawFirst,compact:rawCompact,...query}=z.record(z.string(),z.unknown()).parse(c.req.method==='POST'?await c.req.json():c.req.query());
  const firstRows=rawFirst===undefined?6:z.coerce.number().pipe(z.union([z.literal(3),z.literal(6)])).parse(rawFirst);
  const compact=rawCompact==='true'||rawCompact===true;
  const seen=rawSeen===undefined?[]:z.array(z.string().regex(/^(movie|series):\d+$/)).max(720).parse(rawSeen);
  const input=catalogFilterSchema.parse(query);
  const filters=Object.keys(query).length?{mediaType:input.mediaType,genres:input.genre?[input.genre]:[],minRuntimeMinutes:input.minMinutes??null,maxRuntimeMinutes:input.maxMinutes??null,...(input.watchStatus?{watchStatus:input.watchStatus}:{}),...(input.providerIds?{providerIds:input.providerIds}:{})}:{};
  const batch=rawBatch===undefined?undefined:z.coerce.number().int().min(0).max(firstRows===3?6:5).parse(rawBatch);
  const state=await users.getRecommendationState(userId);
  let decoded:unknown;
  try{decoded=rawPlan?JSON.parse(z.string().parse(rawPlan)):undefined;}catch{throw new HTTPException(400,{message:"Invalid discovery plan."});}
  const plan=decoded===undefined?discoveryShelves(state).map(s=>s.id):z.array(z.string().max(160)).max(36).parse(decoded);
  const rows=await discoverHome(catalog,state,userId,filters,batch,plan,seen,personalizer,firstRows);
  // Record only the lead shelf, not hundreds of titles below the fold.
  if(batch===undefined||batch===0) {
    // Impression telemetry is not a prerequisite for displaying valid picks.
    try { await users.recordRecommendations(userId,rows[0]?.items??[],"discovery-lead"); }
    catch { console.warn('HOME_IMPRESSION_WRITE_FAILED'); }
  }
  c.header("Cache-Control","private, no-store");
  return c.json({data:compact?compactHomeRows(rows):rows,meta:{plan,hasMore:batch!==undefined&&homeWindow(batch,firstRows).end<plan.length}});
});

app.get("/api/catalog", async c => {
  const query = catalogFilterSchema.parse(c.req.query());
  const userId = c.get("authSession").user.id;
  return c.json(await filteredCatalog(catalog, await users.getRecommendationState(userId), userId, query,personalizer));
});

app.post("/api/recommend", async (c) => {
  const body = recommendBodySchema.parse(await c.req.json());
  const userId = c.get("authSession").user.id;
  if (body.viewerIds?.some((id) => id !== userId)) throw new HTTPException(403, { message: "V1 recommendations can only include the current viewer." });
  const state = await users.getRecommendationState(userId);
  const filter = detectSearchIntent("");
  Object.assign(filter, body.filter, { intent: "DISCOVERY" });
  const candidates = await generateCandidates(catalog,state,filter);
  const personal=await personalizer.prepare(candidates,state,userId,filter);
  const ranked = rankCandidates(candidates, filter, { ...state,...personal, viewerIds: [userId], temporaryMoods: filter.moods });
  await users.recordRecommendations(userId,ranked,"browse");
  return c.json({ data: ranked });
});

app.post("/api/surprise", async (c) => {
  const body = surpriseBodySchema.parse(await c.req.json());
  const userId = c.get("authSession").user.id;
  const state = await users.getRecommendationState(userId);
  const filter = detectSearchIntent(body.mood ? `something ${body.mood}` : "what should I watch?");
  filter.maxRuntimeMinutes = body.maxRuntimeMinutes;
  filter.minRuntimeMinutes = body.minRuntimeMinutes;
  filter.mediaType = body.mediaType;
  filter.genres = body.genres;
  filter.providerIds = body.providerIds ?? [];
  filter.intent = "DISCOVERY";
  const result = await pickTitle(catalog,state,userId,filter,body.watchStatus,body.excludedIds,personalizer);
  if (!result) throw new HTTPException(404, { message: "No grounded pick matched those constraints." });
  await users.recordRecommendations(userId,[result],"surprise");
  return c.json({ data: result });
});

app.post("/api/onboarding/analyze", async (c) => {
  const body = onboardingBodySchema.parse(await c.req.json());
  const userId = c.get("authSession").user.id;
  if (!await users.incrementAiUsage(userId, config.AI_DAILY_MESSAGE_LIMIT)) return c.json({ error: { code: "AI_DAILY_LIMIT", message: "Daily AI limit reached. Browse and search still work." } }, 429);
  const analysis = await ai.extractTaste(body.description, body.favorites).catch(() => new AiService("").extractTaste(body.description,body.favorites));
  const explicit = [...body.genres.map((key) => ({ dimension: "genre", key, score: 0.85, confidence: 0.8, evidenceCount: 1, source: "onboarding_explicit" })), ...body.moods.map((key) => ({ dimension: "mood", key, score: 0.85, confidence: 0.8, evidenceCount: 1, source: "onboarding_explicit" }))];
  const signals = [...analysis.signals, ...explicit, ...body.concepts.map(key=>({dimension:"keyword",key,score:.85,confidence:.8,evidenceCount:1,source:"onboarding_explicit"}))];
  await users.upsertTaste(userId, signals);
  const state = await users.getRecommendationState(userId);
  for (const favorite of body.favorites) {
    const item = await catalog.getTitle(favorite.mediaType,favorite.id,state.country);
    if (item) { await users.setFeedback(userId,item.mediaType,item.id,"like"); await users.learnFromTitle(userId,item,"onboarding_favorite"); }
  }
  return c.json({ data: { ...analysis, signals } });
});

app.get('/api/chat',async c=>{
  const before=z.coerce.number().int().positive().optional().parse(c.req.query('before'));
  return c.json({data:await users.conversationHistory(c.get('authSession').user.id,before)});
});
app.get('/api/me/taste-summary',async c=>c.json({data:await new TasteSummary().read(c.get('authSession').user.id)}));
app.post('/api/me/taste-summary',async c=>{
  try {return c.json({data:await new TasteSummary().generate(c.get('authSession').user.id)});}
  catch {throw new HTTPException(503,{message:'Your taste summary could not be updated. Your preferences are unchanged.'});}
});
app.delete('/api/chat',async(c)=>{
  try{await users.clearConversations(c.get('authSession').user.id);}catch(error){if(error instanceof Error&&error.message==='CHAT_BUSY')return c.json({error:{code:'CHAT_BUSY',message:'Wait for your current reply before clearing Chat.'}},409);throw error;}
  return c.json({data:{cleared:true}});
});

app.post("/api/chat", async (c) => {
  const body = chatBodySchema.parse(await c.req.json());
  const userId = c.get("authSession").user.id;
  const requestId=body.requestId??randomUUID(),requests=new ChatRequestRepository();
  const claimed=await requests.claim(userId,requestId,body.message,body.sessionId);
  if(claimed.status==='completed')return c.json({data:claimed.response});
  if(claimed.status!=='claimed')return c.json({error:{code:'CHAT_'+claimed.status.toUpperCase(),message:claimed.status==='busy'?'Nex is still finishing your previous message. Please wait.':'This request could not be safely repeated. Check your chat history and any saved changes before sending a new message.'}},409);
  const confirming=/^(confirm|cancel) changes(?: [a-f0-9-]{36})?$/i.test(body.message);
  if (!confirming && !await users.incrementAiUsage(userId, config.AI_DAILY_MESSAGE_LIMIT)){await requests.interrupt(userId,requestId);return c.json({ error: { code: "AI_DAILY_LIMIT", message: "Daily AI limit reached. Browse and search still work." } }, 429);}
  const run=async(progress?:(event:{phase:string})=>void)=>{
    try{const result=await chat.respond(userId,body.message,body.sessionId,progress);await requests.complete(userId,requestId,result);return result;}
    catch(error){await requests.interrupt(userId,requestId);throw error;}
  };
  if(!c.req.header('accept')?.includes('text/event-stream'))return c.json({data:await run()});
  c.header('Cache-Control','no-cache, no-transform');
  return streamSSE(c,async stream=>{
    let disconnected=false;stream.onAbort(()=>{disconnected=true;});
    const write=async(event:string,data:unknown)=>{if(!disconnected)await stream.writeSSE({event,data:JSON.stringify(data)}).catch(()=>{disconnected=true;});};
    await write('progress',{phase:'understanding'});
    const heartbeat=setInterval(()=>{void write('ping',{});},15000);
    const work=run(event=>{void write('progress',event);});
    // Finish/persist the one bounded request after a phone disconnect. A retry
    // with the same UUID never performs changes a second time.
    if(process.env.VERCEL==='1')waitUntil(work.catch(()=>undefined));
    try{await write('result',{data:await work});}
    catch{await write('error',{code:'CHAT_INCOMPLETE',message:'The connection could not complete this reply. Check chat history and saved changes before retrying.'});}
    finally{clearInterval(heartbeat);}
  });
});

app.get("/api/tv/channels",async c=>{
  const userId=c.get("authSession").user.id;const {profile}=await users.getSettings(userId);
  const q=z.string().max(100).parse(c.req.query("q")??"");const offset=z.coerce.number().int().min(0).max(10000).parse(c.req.query("offset")??0);
  return c.json({data:await epg.listChannels(userId,profile.country,q,offset,c.req.query("favorites")==="true")});
});
app.get('/api/tv/guide',async c=>{
  const input=z.object({start:z.iso.datetime().optional(),q:z.string().max(100).default(''),offset:z.coerce.number().int().min(0).max(10000).default(0),favorites:z.enum(['true','false']).default('false')}).parse(c.req.query());
  const now=new Date();
  const start=input.start?new Date(input.start):new Date(Math.floor(+now/1_800_000)*1_800_000);
  let channelIds:string[]|undefined;
  if(c.req.query('channelIds')) {
    try {channelIds=z.array(z.string().min(1).max(500)).min(1).max(20).parse(JSON.parse(z.string().max(11000).parse(c.req.query('channelIds'))));}
    catch {throw new HTTPException(400,{message:'Invalid channel selection.'});}
  }
  const rawOrder=c.req.query('orderOverrides');
  let parsedOrder:unknown={};
  if(rawOrder){try{parsedOrder=JSON.parse(z.string().max(16000).parse(rawOrder));}catch{throw new HTTPException(400,{message:'Invalid guide ordering.'});}}
  const orderOverrides=z.record(z.string().min(1).max(500),z.boolean()).refine(v=>Object.keys(v).length<=500).parse(parsedOrder);
  if(+start<+now-86400000||+start>+now+14*86400000)throw new HTTPException(400,{message:'Choose a day within the available TV guide.'});
  const userId=c.get('authSession').user.id,{profile}=await users.getSettings(userId);
  c.header('Cache-Control','private, no-store');
  const [guide,preparation]=await Promise.all([epg.guide(userId,profile.country,start,new Date(+start+6*3600000),input.q,input.offset,input.favorites==='true',orderOverrides,channelIds,now),new EpgDemand().status(profile.country,now)]);
  return c.json({data:{...guide,preparation,serverNow:now.toISOString()}});
});
app.post('/api/tv/prepare',async c=>{
  const {profile}=await users.getSettings(c.get('authSession').user.id);
  await prepareCountry(profile.country);
  return c.json({data:await new EpgDemand().status(profile.country)});
});
app.put("/api/me/channel-favorites",async c=>{
  const body=z.object({channelId:z.string().min(1).max(500),favorite:z.boolean()}).strict().parse(await c.req.json());
  const userId=c.get("authSession").user.id;const {profile}=await users.getSettings(userId);
  try{await epg.setChannelFavorite(userId,profile.country,body.channelId,body.favorite);}
  catch(error){if(error instanceof Error&&error.message.startsWith("CHANNEL_"))throw new HTTPException(error.message==="CHANNEL_NOT_FOUND"?404:409,{message:error.message});throw error;}
  return c.json({data:{saved:true}});
});
app.get("/api/tv/discover",async c=>{
  const now=new Date();const userId=c.get("authSession").user.id;const {profile}=await users.getSettings(userId);
  const [live,upcoming]=await Promise.all([epg.listWindow(now,new Date(+now+1),profile.country,userId),epg.listWindow(now,new Date(+now+12*3600000),profile.country,userId,{futureOnly:true})]);
  return c.json({data:{live,upcoming},meta:{country:profile.country}});
});
app.get("/api/tv/channel-schedule",async c=>{
  const userId=c.get("authSession").user.id;const {profile}=await users.getSettings(userId);const now=new Date();
  const id=z.string().min(1).max(500).parse(c.req.query("id"));
  const offset=z.coerce.number().int().min(0).max(10000).parse(c.req.query("offset")??0);
  return c.json({data:await epg.listWindow(now,new Date(+now+48*3600000),profile.country,userId,{channelId:id,offset})});
});
app.get("/api/tv/window", async c=>{
  const input=z.object({bucket:z.enum(["live","soon","next","later"]),offset:z.coerce.number().int().min(0).max(10000).default(0),favorites:z.enum(["true","false"]).default("false"),at:z.iso.datetime().optional()}).parse(c.req.query());
  const now=input.at?new Date(input.at):new Date();
  if(Math.abs(Date.now()-+now)>3600000) throw new HTTPException(400,{message:"Refresh the TV listings."});
  const [from,to]=({live:[0,0],soon:[0,30],next:[30,60],later:[60,720]} as const)[input.bucket];
  const userId=c.get("authSession").user.id; const {profile}=await users.getSettings(userId);
  return c.json({data:await epg.listWindow(new Date(+now+from*60000),new Date(+now+(to?to*60000:1)),profile.country,userId,{futureOnly:input.bucket!=="live",offset:input.offset,favoritesOnly:input.favorites==="true",singleBucket:true})});
});
app.get("/api/tv/live", async (c) => {
  const now = new Date();
  const { country } = await users.getRecommendationState(c.get("authSession").user.id);
  return c.json({ data: await epg.listWindow(now, new Date(now.getTime() + 1_000),country,c.get("authSession").user.id) });
});
app.get("/api/tv/upcoming", async (c) => {
  const now = new Date();
  const hours = z.coerce.number().int().min(1).max(48).parse(c.req.query("hours") ?? 12);
  const { country } = await users.getRecommendationState(c.get("authSession").user.id);
  return c.json({ data: await epg.listWindow(now, new Date(now.getTime() + hours * 3_600_000),country,c.get("authSession").user.id), meta: { country, coverage:country==="MD"?"limited":"source-dependent", sync: await epg.status(country) } });
});

app.get("/api/me/settings", async (c) => {
  const viewer = c.get("authSession").user;
  return c.json({ data: { ...await users.getSettings(viewer.id), user: { name: viewer.name } } });
});
app.put("/api/me/settings", async (c) => {
  const body = settingsBodySchema.parse(await c.req.json()); const userId = c.get("authSession").user.id;
  const { services, audioLanguages, subtitleLanguages, preferOriginal, ...profile } = body;
  if (Object.keys(profile).length) await users.updateSettings(userId, profile);
  if(profile.country)await prepareCountry(profile.country).catch(()=>undefined);
  if (services) await users.replaceServices(userId, services);
  if (audioLanguages || subtitleLanguages || preferOriginal !== undefined) {
    const current = (await users.getSettings(userId)).languages;
    await users.replaceLanguages(userId, audioLanguages ?? current.filter(l=>l.kind==="audio").map(l=>l.languageCode), subtitleLanguages ?? current.filter(l=>l.kind==="subtitle").map(l=>l.languageCode), preferOriginal ?? current.find(l=>l.kind==="audio")?.preferOriginal ?? true);
  }
  return c.json({ data: await users.getSettings(userId) });
});
app.get("/api/me/taste", async (c) => c.json({ data: await users.getTaste(c.get("authSession").user.id) }));
app.put("/api/me/taste", async (c) => { const body = tasteBodySchema.parse(await c.req.json()); await users.upsertTaste(c.get("authSession").user.id, body.signals.map((s)=>({ ...s, source: "explicit_edit" }))); return c.json({ data: body.signals }); });
app.delete("/api/me/taste", async (c) => { await users.clearTaste(c.get("authSession").user.id); return c.body(null, 204); });
app.delete('/api/me/taste/entry',async c=>{
  const {dimension,key}=z.object({dimension:z.string().min(1).max(80),key:z.string().min(1).max(300)}).parse(c.req.query());
  await users.removeTaste(c.get('authSession').user.id,dimension,key);return c.body(null,204);
});
app.get('/api/me/library',async c=>{
  const filters=libraryQuery.parse(c.req.query());
  const userId=c.get('authSession').user.id;
  const {profile,services}=await users.getSettings(userId);
  const {items,...meta}=await library.page(userId,profile.country,services.map(service=>service.providerId),filters);
  return c.json({data:{items,...meta}});
});
app.get("/api/me/watchlist", async (c) => c.json({ data: await users.listWatchlist(c.get("authSession").user.id) }));
app.post("/api/me/watchlist", async (c) => { const body = titleActionSchema.parse(await c.req.json()); const userId=c.get("authSession").user.id; const {profile}=await users.getSettings(userId); const item=await catalog.getTitle(body.mediaType,body.tmdbId,profile.country); if (!item) throw new HTTPException(404); await users.addWatchlist(userId,item); await users.learnFromTitle(userId,item,"watchlist"); return c.json({ data: { saved: true } }, 201); });
app.delete("/api/me/watchlist/:mediaType/:tmdbId", async (c) => { const params = titleParamsSchema.parse(c.req.param()); await users.removeWatchlist(c.get("authSession").user.id, params.mediaType, params.tmdbId); return c.body(null, 204); });
app.get("/api/me/history", async (c) => c.json({ data: await users.listHistory(c.get("authSession").user.id) }));
app.delete("/api/me/history/:mediaType/:tmdbId", async(c)=>{const p=titleParamsSchema.parse(c.req.param());await users.removeWatched(c.get("authSession").user.id,p.mediaType,p.tmdbId);return c.body(null,204);});
app.get("/api/me/feedback", async(c)=>c.json({data:await users.listFeedback(c.get("authSession").user.id)}));
app.delete("/api/me/feedback/:mediaType/:tmdbId", async(c)=>{const p=titleParamsSchema.parse(c.req.param());await users.clearFeedback(c.get("authSession").user.id,p.mediaType,p.tmdbId);return c.body(null,204);});
app.post("/api/me/history", async (c) => { const body=titleActionSchema.parse(await c.req.json());const userId=c.get("authSession").user.id;const {profile}=await users.getSettings(userId);const item=await catalog.getTitle(body.mediaType,body.tmdbId,profile.country);if(!item)throw new HTTPException(404);await users.markWatched(userId,item);return c.json({data:{watched:true}},201); });
app.put("/api/me/feedback", async (c) => { const body = feedbackBodySchema.parse(await c.req.json()); const userId=c.get("authSession").user.id; const {profile}=await users.getSettings(userId); const item=await catalog.getTitle(body.mediaType,body.tmdbId,profile.country); if (!item) throw new HTTPException(404); await users.applyFeedback(userId,item,body.reaction); return c.json({ data: body }); });
app.post("/api/me/rejections", async(c)=>{ const body=titleParamsSchema.parse(await c.req.json()); await users.rejectTitle(c.get("authSession").user.id,body.mediaType,body.tmdbId); return c.body(null,204); });
app.get("/api/me/reminders", async (c) => c.json({ data: await users.listReminders(c.get("authSession").user.id) }));
app.post("/api/me/reminders", async (c) => { const body = reminderBodySchema.parse(await c.req.json()); return c.json({ data: await users.createReminder(c.get("authSession").user.id, body.epgProgramId, body.offsetMinutes) }, 201); });
app.delete("/api/me/reminders/:id", async (c) => { const removed = await users.deleteReminder(c.get("authSession").user.id, c.req.param("id")); if (!removed) throw new HTTPException(404, { message: "Reminder not found." }); return c.body(null, 204); });

app.on(["GET", "POST"], "/api/internal/epg/sync", async (c) => {
  const supplied = c.req.header("authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  if (!safeSecretEqual(supplied, config.EPG_SYNC_SECRET)) return c.json({ error: { code: "UNAUTHORIZED", message: "Invalid sync credential." } }, 401);
  const country = (c.req.query("country") ?? config.EPG_COUNTRIES.split(",")[0]!).toUpperCase();
  if (!config.EPG_COUNTRIES.split(",").includes(country)) throw new HTTPException(400, { message: "Country is not enabled for synchronization." });
  return c.json({ data: await new EpgService(getDatabase(),createEpgProvider(country)).sync() });
});

app.notFound((c) => c.json({ error: { code: "NOT_FOUND", message: "Route not found." } }, 404));

function safeSecretEqual(left: string, right: string): boolean {
  const leftBuffer = Buffer.from(left); const rightBuffer = Buffer.from(right);
  return leftBuffer.length === rightBuffer.length && timingSafeEqual(leftBuffer, rightBuffer);
}

export default app;
