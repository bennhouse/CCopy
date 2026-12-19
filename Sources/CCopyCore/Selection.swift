import Foundation

/// The paths a person leaves out of a backup.
public enum Selection {
    /// The path itself or the folder above it that is left out.
    public static func excluder(of rel: String, _ excluded: Set<String>) -> String? {
        var r = rel
        while !r.isEmpty {
            if excluded.contains(r) { return r }
            r = (r as NSString).deletingLastPathComponent
        }
        return nil
    }

    public static func toggled(_ rel: String, _ excluded: Set<String>, _ root: URL) -> Set<String> {
        var set = excluded
        if let top = excluder(of: rel, excluded) {
            // Back in: if a folder above was out, everything else in it stays out.
            set.remove(top)
            var here = top
            while here != rel {
                let next = here + "/" + rel.dropFirst(here.count + 1).split(separator: "/")[0]
                for n in Backup.browse(root, here) where here + "/" + n.name != next { set.insert(here + "/" + n.name) }
                here = next
            }
        } else {
            let mixed = set.contains { $0.hasPrefix(rel + "/") }
            set = set.filter { !$0.hasPrefix(rel + "/") }
            if !mixed { set.insert(rel) }
        }
        return set
    }
}
