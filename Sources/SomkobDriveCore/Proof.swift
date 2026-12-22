/// How a bench knows that a music page is open. "Done" from the engine is not proof.
public enum Proof {
    /// The page of an artist or a playlist has a shuffle switch with its name ("Enable Shuffle for Radiohead", "Enable Smart Shuffle for Liked Songs").
    /// Search results, the sidebar and the player bar show the name too, but never that switch.
    public static func opened(_ name: String, in targets: [Target]) -> Bool {
        let wanted = "shuffle for " + Router.key(name)
        return targets.contains { let label = Router.key($0.label); return $0.role == "button" && (label == wanted || label.hasSuffix(" " + wanted)) }
    }
}
