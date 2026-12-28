import Foundation

/// The names of the system the app runs on, used in the interface.
public enum VoiceGardenPlatform {
    /// The system's own name, such as "macOS" or "iOS".
    public static let name: String = {
        #if os(macOS)
        return "macOS"
        #elseif os(iOS)
        return "iOS"
        #elseif os(tvOS)
        return "tvOS"
        #elseif os(watchOS)
        return "watchOS"
        #else
        return "this system"
        #endif
    }()

    /// Where the user chooses the voice that the system speaks with.
    public static let spokenContent: String = {
        #if os(macOS)
        return "System Settings → Accessibility → Spoken Content"
        #else
        return "Settings → Accessibility → Spoken Content → Voice"
        #endif
    }()

    /// The address of the page that opens the system's accessibility settings, when
    /// the system has one that an app may open.
    public static var accessibilitySettings: URL? {
        #if os(macOS)
        return URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")
        #else
        // iOS has no public address for the spoken content page.
        return nil
        #endif
    }
}
