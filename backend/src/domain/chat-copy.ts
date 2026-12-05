import type {ChatBlock} from './types.js';

export const chatVoice = 'Write like a thoughtful person having a conversation, not a search report. Answer the actual question first. Use everyday words, contractions, and short paragraphs. No em dashes, sales language, exaggerated enthusiasm, or phrases such as grounded matches, catalog-based candidates, and curated selections. Be specific about what is known and what changed. Do not claim any action unless the application confirms it.';

export const chatFormatting = 'In reply text, use **bold** sparingly for film or series titles and *italics* for gentle emphasis. Use short ## headings for substantive replies with distinct sections, and put separate options or steps on their own lines with a "- " bullet. Keep short conversational replies in ordinary paragraphs. Do not use Markdown tables.';

export function usableChatSuggestions(values: readonly string[]): string[] {
  const found = new Set<string>();
  const suggestions: string[] = [];
  for (const value of values) {
    const message = value.trim();
    const key = message.toLowerCase();
    if (!message || Array.from(message).length > 56 || message.split(/\s+/u).length > 8 ||
      /[\r\n\t|]|\s[/•·]\s|\.{2,}|…|[:;,/]$|^(?:[-*#>]|\d+\.\s)|^(confirm|cancel) changes\b/iu.test(message) ||
      /[.!?]\s+\p{Lu}/u.test(message) || found.has(key)) continue;
    found.add(key);
    suggestions.push(message);
    if (suggestions.length === 3) break;
  }
  return suggestions;
}

// Only assistant prose is changed, never card titles, URLs, IDs or user messages.
export const cleanChatCopy=(text:string)=>text.replace(/\s*\u2014\s*/g,', ');
export function cleanChatBlocks(blocks:ChatBlock[]):ChatBlock[] {
  return blocks.flatMap((b): ChatBlock[] => {
    if (!('content' in b)) return b.type === 'quick_actions' && !b.actions.length ? [] : [b];
    const content=cleanChatCopy(b.content);
    if(b.type!=='knowledge')return [{...b,content}];
    const offset=(at:number)=>cleanChatCopy(b.content.slice(0,at)).length;
    return [{...b,content,citations:b.citations.map(c=>({...c,start:offset(c.start),end:offset(c.end)}))}];
  });
}
