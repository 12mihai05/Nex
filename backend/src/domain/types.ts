import { z } from "zod";
import { castCreditSchema } from "./people.js";

export const mediaTypeSchema = z.enum(["movie", "series"]);
export type MediaType = z.infer<typeof mediaTypeSchema>;
export const recommendationEngineSchema = z.enum(["baseline", "semantic", "semantic_ai"]);
export type RecommendationEngine = z.infer<typeof recommendationEngineSchema>;

export const availabilitySchema = z.object({
  providerId: z.number().int(),
  providerName: z.string(),
  logoUrl: z.string().nullable(),
  access: z.enum(["included", "free", "ads", "rent", "buy", "subscription_required"]),
  owned: z.boolean(),
});
export const isStreamingAccess = (access: z.infer<typeof availabilitySchema>["access"]) =>
  access === "included" || access === "free" || access === "ads";

export const contentItemSchema = z.object({
  id: z.number().int(),
  mediaType: mediaTypeSchema,
  title: z.string(),
  originalTitle: z.string().nullable(),
  matchedTitle: z.string().optional(),
  overview: z.string(),
  overviewLanguage: z.string().nullable().optional(),
  overviewFallbackChecked: z.boolean().optional(),
  releaseDate: z.string().nullable().optional(),
  releaseCountry: z.string().optional(),
  cinemaDateKind: z.enum(['initial','reissue','unknown']).optional(),
  year: z.number().int().nullable(),
  runtimeMinutes: z.number().int().positive().nullable(),
  seasonCount: z.number().int().nonnegative().nullable().optional(),
  rating: z.number().min(0).max(10).nullable(),
  voteCount: z.number().int().nonnegative().optional(),
  countries: z.array(z.string()).optional(),
  collection: z.string().nullable().optional(),
  popularity: z.number().nonnegative(),
  posterUrl: z.string().nullable(),
  backdropUrl: z.string().nullable(),
  genres: z.array(z.string()),
  genreIds: z.array(z.number().int()),
  moods: z.array(z.string()),
  keywords: z.array(z.string()),
  cast: z.array(z.string()),
  castCredits: z.array(castCreditSchema).optional(),
  castCount: z.number().int().nonnegative().optional(),
  director: z.string().nullable(),
  originalLanguage: z.string().nullable(),
  availability: z.array(availabilitySchema),
  availabilityStatus: z.enum(["reported", "unavailable"]).optional(),
  availabilityLink: z.string().url().optional(),
});
export type ContentItem = z.infer<typeof contentItemSchema>;

export const filterQuerySchema = z.object({
  intent: z.enum(["TITLE_LOOKUP", "DISCOVERY", "PERSON_LOOKUP", "AVAILABILITY_LOOKUP"]),
  query: z.string().default(""),
  mediaType: z.enum(["movie", "series", "any"]).default("any"),
  availabilityScope: z.enum(["owned_services", "all_providers"]).default("owned_services"),
  providerIds: z.array(z.number().int()).default([]),
  maxRuntimeMinutes: z.number().int().positive().nullable().default(null),
  minRuntimeMinutes: z.number().int().positive().nullable().default(null),
  genres: z.array(z.string()).default([]),
  genreMatch: z.enum(["any","all"]).default("any").describe("all for a requested genre combination (horror comedy); any for alternatives (horror OR comedy)."),
  moods: z.array(z.string()).default([]),
  excludedMoods: z.array(z.string()).default([]),
  keywords: z.array(z.string().max(80)).max(8).default([]).describe("Requested story concepts/themes, not inferred genres. E.g. underdog, time loop, friendship."),
  keywordMatch:z.enum(["any","all"]).default("any").describe("all only when the user requires concepts combined in the same film; any for alternatives."),
  excludedKeywords: z.array(z.string().max(80)).max(8).default([]),
  originalLanguages: z.array(z.string().regex(/^[a-z]{2}$/)).max(5).default([]).describe("Only explicit original-language constraints; not subtitle availability."),
  excludeWatched: z.boolean().default(true),
  tvWindow: z.enum(["live", "tonight", "tomorrow"]).nullable().default(null),
  similarTo: z.string().max(160).nullable().default(null),
});
export type FilterQuery = z.infer<typeof filterQuerySchema>;

export const tasteConditionSchema=z.object({dimension:z.enum(['genre','keyword','mood','language','country','format','actor','director','decade']),values:z.array(z.string().min(1).max(80)).min(1).max(60),match:z.enum(['any','only']).nullable().optional()});
export const tasteSignalSchema = z.object({
  dimension: z.string(),
  key: z.string(),
  score: z.number().min(-1).max(1),
  confidence: z.number().min(0).max(1),
  evidenceCount: z.number().int().positive(),
  source: z.string(),
  explicit: z.boolean().optional(),
  exclude: z.boolean().optional(),
  lastEvidenceAt: z.string().optional(),
  updatedAt: z.string().optional(),
  sources: z.array(z.string()).optional(),
  conditions:z.array(tasteConditionSchema).max(5).optional(),
  statement: z.string().max(600).optional(),
  meaning: z.string().max(400).optional(),
  example:z.object({tmdbId:z.number().int().positive(),mediaType:z.enum(['movie','series']),title:z.string().min(1).max(300)}).optional(),
});
export type TasteSignal = z.infer<typeof tasteSignalSchema>;

export const chatBlockSchema = z.discriminatedUnion("type", [
  z.object({type:z.literal('knowledge'),content:z.string(),citations:z.array(z.object({title:z.string(),url:z.string().url(),start:z.number().int(),end:z.number().int()})).max(30)}),
  z.object({ type: z.literal("text"), content: z.string(), purpose: z.literal('answer').optional() }),
  z.object({type:z.literal('library_changes'),status:z.enum(['preview','saved']),items:z.array(z.object({
    id:z.number().int(),mediaType:z.enum(['movie','series']),title:z.string(),year:z.number().nullable(),posterUrl:z.string().nullable(),changes:z.array(z.string()),
  })).max(50)}),
  z.object({ type: z.literal("movie_carousel"), items: z.array(contentItemSchema).max(12) }),
  z.object({ type: z.literal("tv_carousel"), items: z.array(z.record(z.string(), z.unknown())).max(12) }),
  z.object({ type: z.literal("availability_block"), item: contentItemSchema }),
  z.object({ type: z.literal("quick_actions"), actions: z.array(z.string()).max(6) }),
  z.object({ type: z.literal("confirmation"), content: z.string(), action: z.discriminatedUnion("type",[
    z.object({ type: z.literal("setReminder"), id: z.string(), epgProgramId:z.string(), title: z.string(), channelName:z.string().nullable().optional(), country:z.string().optional(), startsAt: z.string(), offsetMinutes: z.number().int() }),
    z.object({ type:z.literal("cancelReminder"), id:z.string(), epgProgramId:z.string() }),
  ]).optional() }),
  z.object({ type: z.literal("empty_state"), title: z.string(), message: z.string() }),
]);
export type ChatBlock = z.infer<typeof chatBlockSchema>;

export interface RecommendationEvidence {
  code: string;
  label: string;
  weight: number;
  explanation?: string;
}

export interface RankedContent {
  item: ContentItem;
  score: number;
  reason: string;
  explanation?: string;
  evidence: RecommendationEvidence[];
}
