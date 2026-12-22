import Foundation

/// Decides whether keys may go out now, from which app macOS says has the keyboard.
public enum KeyOwner {
    /// With other requests running, the wanted app must have the keyboard for certain.
    /// Alone, only another ordinary app in the way stops the keys. An unknown answer, or a system panel
    /// such as a save dialog, counts as the front app, as macOS does not name an owner for every app.
    public static func ready(owner: Int32?, wanted: Int32, ownerIsApp: Bool, alone: Bool) -> Bool {
        if owner == wanted { return true }
        return alone && (owner == nil || !ownerIsApp)
    }
}
