import Foundation

/// Workspace file versions — the pure rules the UI needs. Mirrors the web's
/// `lib/file-versions.ts`; the database enforces every one of them
/// (migration `20261201020000_file_versions.sql`), these only let the UI say
/// so up front. No dependencies, so it can be exercised on its own.
public enum FileVersionRules {
    /// Most versions a single file keeps (DB: `file_version_limit()`).
    public static let limit = 10
    /// Longest version note the DB accepts.
    public static let noteMax = 280

    /// True when the file can't take another version until one is deleted.
    /// A missing count (an older payload) is one version.
    public static func isAtLimit(_ versionCount: Int?) -> Bool {
        (versionCount ?? 1) >= limit
    }

    /// Slots left before the cap (never negative).
    public static func slotsLeft(_ versionCount: Int?) -> Int {
        max(0, limit - (versionCount ?? 1))
    }

    /// "v3".
    public static func label(_ versionNo: Int) -> String { "v\(versionNo)" }

    /// Storage key for a new version's bytes: `<folder>/<file>/<uuid>.<ext>`.
    /// `add_file_version` refuses any path outside `<folder>/<file>/`, and
    /// the bucket's policies key off the first segment, so this layout is
    /// load-bearing. Ids are lower-cased to match Postgres' uuid text.
    public static func storagePath(folderId: String, fileId: String, uploadId: String, ext: String) -> String {
        let cleaned = String(ext.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))
        return "\(folderId.lowercased())/\(fileId.lowercased())/\(uploadId.lowercased()).\(cleaned.isEmpty ? "bin" : cleaned)"
    }

    /// Whether a comment belongs on the waveform of the version on screen.
    /// Legacy comments (no version) and the current version's are placed;
    /// older versions' are listed with a tag, their moments having changed.
    public static func isCommentOnVersion(_ commentVersionNo: Int?, current: Int?) -> Bool {
        guard let commentVersionNo, let current else { return true }
        return commentVersionNo == current
    }

    /// The DB's error codes for the version RPCs → a human sentence.
    public static func message(forServerError raw: String) -> String {
        if raw.contains("version_limit_reached") {
            return "A file keeps up to \(limit) versions. Delete an old version to add a new one."
        }
        if raw.contains("last_version") { return "That's the only version — delete the file instead." }
        if raw.contains("already_current") { return "That's already the current version." }
        if raw.contains("forbidden_on_service_order_folder") { return "Versions in an order folder can't be deleted." }
        if raw.contains("order_not_started") { return "Files can be added once the order begins." }
        if raw.contains("account_suspended") { return "You can't change files while your account is suspended." }
        if raw.contains("note_too_long") { return "Keep the note under \(noteMax) characters." }
        if raw.contains("not_authorized") { return "Only people who can edit this folder can change versions." }
        return "Something went wrong. Try again in a moment."
    }
}
