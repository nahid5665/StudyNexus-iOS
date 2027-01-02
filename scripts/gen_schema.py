import re
import sys

src_path = sys.argv[1]
out_path = sys.argv[2]
src = open(src_path, encoding="utf-8").read()

pattern = re.compile(r'SqlMigration\(\s*version\s*=\s*(\d+),\s*name\s*=\s*"([^"]+)",\s*sql\s*=\s*"""(.*?)"""\.trimIndent\(\),', re.S)
blocks = pattern.findall(src)
assert len(blocks) == 9, len(blocks)

out = []
out.append('''import Foundation

public struct SqlMigration: Sendable {
    public let version: Int
    public let name: String
    public let sql: String
}

/// Verbatim SQLite schema migrations 0001-0009 mirrored from StudyNexus Desktop.
public enum SchemaMigrations {
    public static let latestSchemaVersion = 9
    public static let defaultRoadmapColor = "#3D6FB3"

    /// Cobalt, Teal, Violet, Terracotta, Moss, Berry, Ochre, Slate.
    public static let curatedRoadmapColors: [String] = [
        "#3D6FB3", "#2E8B84", "#7A5BB0", "#B8613B", "#4A7C59", "#A85475", "#8C6D2E", "#526A82",
    ]

    public static func normalizeCuratedColor(_ raw: String) throws -> String {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard curatedRoadmapColors.contains(normalized) else {
            throw BackupError("Color '\\(raw)' is not one of the 8 curated roadmap swatches.")
        }
        return normalized
    }

    public static let migrations: [SqlMigration] = [''')
for version, name, sql in blocks:
    sql_clean = sql.strip("\n")
    # Kotlin trimIndent already removes common indentation; Swift raw string keeps relative indentation.
    out.append('        SqlMigration(version: %s, name: "%s", sql: #"""\n%s\n"""#),' % (version, name, sql_clean))
out.append('''    ]
}
''')
open(out_path, "w", encoding="utf-8", newline="\n").write("\n".join(out))
print("migrations:", len(blocks))
