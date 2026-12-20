// Words -> the vowel of each syllable, for the formant singer. Rough English spelling rules,
// good enough to make "getting on the moon" sound like e-i-o-uh-u rather than one long "ah".
export type Vowel = "a" | "e" | "i" | "o" | "u";

const GROUPS: [RegExp, Vowel][] = [
  [/^(oo|ou|ew|ue|u)/, "u"],
  [/^(ee|ea|ie|ey|i|y)/, "i"],
  [/^(ai|ay|ei|e)/, "e"],
  [/^(oa|ow|oi|oy|o|au|aw)/, "o"],
  [/^a/, "a"],
];

export function lyricsToVowels(lyrics: string): Vowel[] {
  const vowels: Vowel[] = [];
  for (const raw of lyrics.toLowerCase().split(/[^a-z']+/)) {
    const word = raw.replace(/'/g, "");
    if (!word) continue;
    // A trailing silent "e" isn't a syllable ("moon" vs "time").
    const body = word.length > 3 && /[^aeiouy]e$/.test(word) ? word.slice(0, -1) : word;
    const groups = body.match(/[aeiouy]+/g) ?? [];
    if (!groups.length) {
      vowels.push("a");
      continue;
    }
    for (const g of groups) vowels.push(GROUPS.find(([re]) => re.test(g))?.[1] ?? "a");
  }
  return vowels.length ? vowels : ["a"];
}
