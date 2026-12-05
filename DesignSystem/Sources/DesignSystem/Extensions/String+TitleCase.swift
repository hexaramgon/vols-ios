//
//  String+TitleCase.swift
//  Volspire
//
//  Title Case for UI labels — buttons, headers, sheet / modal titles, field
//  labels, menu items (product decision 2026-12-01, web `lib/title-case.ts`:
//  every button and header reads in Title Case). Body copy, captions and
//  toggle labels stay sentence case.
//
//  Apple's title style: every word capitalised except articles, coordinating
//  conjunctions and prepositions of four or fewer letters, which stay
//  lowercase unless they open or close the label or follow a break (":",
//  "·", "—", "–", "|", "?", "!"). Words that already carry deliberate casing
//  or aren't plain words are left exactly as written: "v3", "MP3", "iOS",
//  "@username", "#tag", URLs, emails, file names — and anything in quotes
//  (`Delete "beats wip"?`: a name someone typed, quoted inside a fixed
//  label). Keep in step with the web.
//

import Foundation

public extension String {
    /// "Make new link" → "Make New Link"; "Add to playlist" → "Add to Playlist".
    var titleCased: String { TitleCase.convert(self) }
}

enum TitleCase {
    // "up" / "off" are left out on purpose: in UI they're nearly always verb
    // particles ("Sign Up", "Turn Off Link"), which title style capitalises.
    private static let small: Set<String> = [
        "a", "an", "the", "and", "but", "or", "nor", "for", "so", "yet",
        "as", "at", "by", "in", "of", "on", "to", "via", "per", "vs", "vs.",
        "from", "into", "onto", "with", "over", "upon", "near", "past", "till",
    ]
    private static let breakAfter: Set<Character> = [":", "·", "—", "–", "|", "?", "!"]
    private static let leadingPunct: Set<Character> = ["(", "\"", "'", "“", "‘", "["]
    private static let trailingPunct: Set<Character> = [")", "\"", "'", "”", "’", "]", ".", ",", ";", ":", "!", "?", "…"]
    private static let openQuotes: Set<Character> = ["\"", "“", "‘", "«"]
    private static let closeQuotes: Set<Character> = ["\"", "”", "’", "»"]

    /// Whether `word` ends the quote it's in (a closing mark before any
    /// trailing punctuation). The opening word's own first mark doesn't count.
    private static func closesQuote(_ word: String, opening: Bool) -> Bool {
        var s = Substring(word)
        if opening { s = s.dropFirst() }
        while let l = s.last, !closeQuotes.contains(l), ".,;:!?…)".contains(l) { s = s.dropLast() }
        return s.last.map(closeQuotes.contains) ?? false
    }

    static func convert(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        // Runs of whitespace / non-whitespace, so the exact spacing survives.
        var parts: [String] = []
        for ch in input {
            if let last = parts.last, last.last?.isWhitespace == ch.isWhitespace {
                parts[parts.count - 1].append(ch)
            } else {
                parts.append(String(ch))
            }
        }
        let wordCount = parts.filter { !$0.first!.isWhitespace }.count
        var index = 0
        var prevBreak = true // the first word counts as after a break
        var inQuote = false
        return parts.map { part -> String in
            if part.first!.isWhitespace { return part }
            let isLast = index == wordCount - 1
            index += 1
            let atBreak = prevBreak
            prevBreak = part.last.map(breakAfter.contains) ?? false
            // Quoted text is someone's own words: exactly as written.
            if inQuote || openQuotes.contains(part.first!) {
                inQuote = !closesQuote(part, opening: !inQuote)
                return part
            }
            if isUntouchable(part) { return part }
            if !atBreak, !isLast, small.contains(core(part.lowercased())) { return part.lowercased() }
            return capitalize(part)
        }.joined()
    }

    /// The word without wrapping punctuation: "(optional)" → "optional".
    private static func core(_ word: String) -> String {
        var s = Substring(word)
        while let f = s.first, leadingPunct.contains(f) { s = s.dropFirst() }
        while let l = s.last, trailingPunct.contains(l) { s = s.dropLast() }
        return String(s)
    }

    /// Leave as-is: already-cased or not a plain word.
    private static func isUntouchable(_ word: String) -> Bool {
        let c = core(word)
        guard let first = c.first else { return true }
        if "@#/".contains(first) { return true }                     // @user, #tag, /path
        let chars = Array(c)
        if chars.count >= 3, (1..<chars.count - 1).contains(where: { i in   // file.mp3, url.com
            chars[i] == "." && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                && (chars[i + 1].isLetter || chars[i + 1].isNumber)
        }) { return true }
        if c.contains(where: \.isNumber) { return true }             // v3, 30s, MP3, 2026
        if c.dropFirst().contains(where: \.isUppercase) { return true } // iOS, MacBook, AI
        return false
    }

    private static func capitalize(_ word: String) -> String {
        // Leading punctuation stays put: "(optional)" → "(Optional)".
        guard let i = word.firstIndex(where: \.isLetter) else { return word }
        var out = String(word[..<i]) + word[i].uppercased()
        // Hyphenated compounds capitalise each part: "Follow-up" → "Follow-Up".
        var afterHyphen = false
        for ch in word[word.index(after: i)...] {
            out.append(afterHyphen && ch.isLowercase ? Character(ch.uppercased()) : ch)
            afterHyphen = ch == "-"
        }
        return out
    }
}
