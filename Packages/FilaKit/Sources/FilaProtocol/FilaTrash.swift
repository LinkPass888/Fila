import Foundation

public enum FilaTrash {
    public static let directoryName = ".fila-trash"
    /// The in-process (sandboxed) backend's trash lives in the app's own
    /// container: neither the volume root (/private/var) nor /var/mobile
    /// itself is writable with the access the escape grants, and the
    /// container is on the data volume, so moves stay same-volume renames.
    /// It goes away with the app on uninstall or a signing change.
    public static var localBase: String { NSHomeDirectory() + "/Library" }
    public static let originAttribute = "wiki.qaq.fila.origin"
    public static let jobAttribute = "wiki.qaq.fila.trash-job"

    public static func directory(under base: String) -> String {
        base == "/" ? "/" + directoryName : base + "/" + directoryName
    }

    /// Appends `-<suffix>`, truncating the stem on a Unicode scalar boundary to fit within `NAME_MAX` (255 bytes).
    public static func itemName(_ name: String, suffix: Int) -> String {
        guard suffix > 0 else { return name }
        let tail = "-\(suffix)"
        let budget = 255 - tail.utf8.count
        var stem = String.UnicodeScalarView()
        var length = 0
        for scalar in name.unicodeScalars {
            length += UTF8.width(scalar)
            guard length <= budget else { break }
            stem.append(scalar)
        }
        return String(stem) + tail
    }
}
