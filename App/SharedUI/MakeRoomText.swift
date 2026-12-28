import AMDBKit

/// What making room says about itself, the same on every device.
enum MakeRoomText {
    static let trashNote = "They go to put.io's Trash, and are deleted from there too if that's what it takes to free the space."

    static func name(_ mode: MakeRoomMode) -> String {
        switch mode {
        case .ask: "Ask first"
        case .automatic: "Delete automatically"
        case .off: "Don't make room"
        }
    }

    /// Under the setting: what the picked choice does.
    static func explanation(_ mode: MakeRoomMode) -> String {
        switch mode {
        case .ask:
            "Shows what would be deleted, the downloads you haven't watched for the longest first, and asks once. "
                + "Nothing you're watching or saved to My List is ever offered."
        case .automatic:
            "Deletes the downloads you haven't watched for the longest without asking, for good if put.io's Trash still "
                + "counts them, and tells you what went. Nothing you're watching or saved to My List is ever deleted."
        case .off:
            "Just says there isn't enough space."
        }
    }
}

extension AppModel {
    /// "Don't ask again" in the make-room question.
    func makeRoomWithoutAsking() {
        var settings = settings
        settings.makeRoomMode = .automatic
        updateSettings(settings)
    }
}
