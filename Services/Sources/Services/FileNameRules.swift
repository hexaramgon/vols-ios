import Foundation

/// File names in the UI (web: `lib/file-name.ts`). A workspace file's stored
/// name keeps its extension ("Beat.mp3") — downloads save under it — but the
/// app shows it WITHOUT one ("Beat"): the row's caption already says
/// "MP3 · 3:12 · 4 MB". Rename edits the same base; `rename_file` keeps the
/// extension.
public enum FileNameRules {
    /// "Beat.mp3" → "Beat". Leaves "notes", "Mix v1.2" (a number, not a type)
    /// and dot-files alone.
    public static func displayName(_ name: String) -> String {
        guard let range = extensionRange(name) else { return name }
        return String(name[..<range.lowerBound])
    }

    /// "Beat.MP3" → "mp3", or nil.
    public static func fileExtension(_ name: String) -> String? {
        guard let range = extensionRange(name) else { return nil }
        return String(name[range].dropFirst()).lowercased()
    }

    /// The ".ext" suffix: 1–5 ASCII letters/digits, not all digits, not the
    /// whole name.
    private static func extensionRange(_ name: String) -> Range<String.Index>? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let ext = name[name.index(after: dot)...]
        guard (1...5).contains(ext.count),
              ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              !ext.allSatisfy(\.isNumber) else { return nil }
        return dot..<name.endIndex
    }
}
