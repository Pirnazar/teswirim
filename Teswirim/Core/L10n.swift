import Foundation

/// Localization entry point usable from platform-independent code (also compiled on Windows/Linux for tests).
public enum L10n {
    public static func t(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    public static func f(_ key: String, _ args: CVarArg...) -> String {
        String(format: NSLocalizedString(key, comment: ""), arguments: args)
    }
}
