import CoreNetwork

/// Words for a person about a pack call that did not succeed, and about an invitation they accepted: the web's `packErrorMessage`
/// (packApi.js) and `joinedMessage` (useInviteLink.js). Only the app's own words: a server's text is never shown, since a failure the
/// server did not mean to happen can carry its internals.
public enum PackMessages {
    private static let notFound = "That mission pack has been removed, or you are no longer in it."

    private static let messages = [
        "feature_disabled": "Mission Packs are disabled for your account.",
        "pack_not_found": notFound,
        "pack_read_only": "You can view this pack but not change it.",
        "owner_only": "Only the pack's owner can do that.",
        "pack_finished": "This pack is finished. It is read-only until its owner reopens it.",
        "invalid_name": "Give it a name of 1 to 100 characters.",
        "invalid_description": "The description can be 2,000 characters at most.",
        "item_too_large": "That is larger than a pack item can be (5 MB).",
        "item_not_found": "That item is no longer in the pack.",
        "item_exists": "The pack already has that item.",
        "source_not_found": "That is no longer in your Library.",
        "mission_not_supported": "Imported AMPS missions cannot go in a pack yet. Sketched routes can.",
        "unreadable_source": "That Library item cannot be read.",
        "not_your_original": "Only the person who copied this in can update it from the original.",
        "original_gone": "The original is no longer in your Library.",
        "original_unknown":
            "This copy does not say which Library item it came from, so it cannot be updated from it. Add the original again instead.",
        "empty_point_set": "A point set with no points cannot be saved.",
        "not_a_teammate": "Only people on one of your teams can be added by name. Invite anyone else by email.",
        "already_member": "They are already in it.",
        "member_not_found": "They are no longer a member.",
        "owner_must_transfer": "Make someone else the owner first.",
        "invalid_email": "Enter a valid email address.",
        "invalid_role": "Choose a role.",
        "rate_limited": "Too many invitations for now. Try again later.",
        "invite_gone": "That invitation has already been used or was withdrawn.",
        "invite_expired": "That invitation has expired. Ask whoever sent it for a new one.",
        "invite_not_found": "That invitation link is not valid.",
        "team_not_found": "That team is gone, or you are no longer in it.",
        "team_managers_only": "Only the team's owner or an admin can do that.",
        "not_in_team": "You can only share a pack with a team you are in.",
        "invalid_query": "Type at least two characters.",
    ]

    /// What to tell the person about `failure`.
    public static func words(_ failure: PackFailure) -> String {
        if failure.status == 0 { return "There is no connection to the server. Try again when you are back online." }
        if let words = failure.code.flatMap({ messages[$0] }) { return words }
        switch failure.status {
        case 404: return notFound
        case 403: return "You do not have permission to do that."
        case 429: return "Too many requests. Wait a moment and try again."
        default: return "Something went wrong on the server. Try again."
        }
    }

    public static func words(_ error: any Error) -> String { words(PackFailure(error)) }

    /// What to tell the person once an invitation has let them in.
    public static func joined(_ answer: InviteAccepted) -> String {
        if let pack = answer.pack { return "You joined \(pack.name) as \(role(pack.role))." }
        if let team = answer.team { return "You joined the team \(team.name)." }
        return "You accepted the invitation."
    }

    private static func role(_ role: String) -> String {
        switch role {
        case "viewer": "a viewer"
        case "admin": "an admin"
        case "owner": "the owner"
        case "member": "a member"
        default: "an editor"
        }
    }
}
