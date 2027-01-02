import re
import sys

src_path = sys.argv[1]
out_path = sys.argv[2]
src = open(src_path, encoding="utf-8").read()
pairs = re.findall(r'"([^"]+)" to "([^"]+)"', src)
seen = set()
lines = []
for k, v in pairs:
    if k.lower() in seen:
        continue
    seen.add(k.lower())
    lines.append('        "%s": "%s",' % (k.lower(), v))
out = '''import Foundation

/// Windows time zone names (as Outlook/Exchange write them) with their IANA equivalents.
enum WindowsZones {
    private static let names: [String: String] = [
%s
    ]

    static func zone(_ windowsName: String) -> TimeZone? {
        guard let iana = names[windowsName.trimmingCharacters(in: .whitespaces).lowercased()] else { return nil }
        return TimeZone(identifier: iana)
    }

    static var ianaNames: [String] { Array(names.values) }
}
''' % "\n".join(lines)
open(out_path, "w", encoding="utf-8", newline="\n").write(out)
print("entries:", len(lines))
