import { z } from "zod";
import type { ContentItem } from "./types.js";

export const personId = z.coerce.number().int().positive();
export const castCreditSchema = z.object({
  id: z.number().int().positive(),
  name: z.string().min(1),
  order: z.number().int().nonnegative(),
  character: z.string().nullable(),
  profileUrl: z.string().nullable(),
});

export interface Person {
  id: number;
  name: string;
  profileUrl: string | null;
  knownFor: string[];
  department: string | null;
}

export interface PeopleSearchPage {
  people: Person[];
  hasMore: boolean;
}

export const filmographyQuerySchema = z.object({
  mediaType: z.enum(["any", "movie", "series"]).default("any"),
  genre: personId.optional(),
  coStar: personId.optional(),
  coStars: z.string().regex(/^[1-9][0-9]*(?:,[1-9][0-9]*)*$/)
    .transform(value => value.split(",").map(Number))
    .pipe(z.array(z.number().int().positive())).optional(),
  q: z.string().trim().max(1000).optional(),
  after: z.string().regex(/^(?:[0-9]{4}-[0-9]{2}-[0-9]{2})?\/(?:movie|series):[1-9][0-9]*$/).max(64).optional(),
});
export type FilmographyQuery = z.infer<typeof filmographyQuerySchema>;

export function filmographyCoStars(query: FilmographyQuery): number[] {
  return [...new Set([...(query.coStar === undefined ? [] : [query.coStar]), ...(query.coStars ?? [])])];
}

export interface FilmographyPage {
  person: Person;
  coStar: Person | null;
  genres: Array<{id: number; name: string}>;
  credits: Array<{item: ContentItem & {metadataOnly: true}; characters: string[]}>;
  next: string | null;
}
