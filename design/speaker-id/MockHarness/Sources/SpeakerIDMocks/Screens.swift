import SwiftUI

@MainActor
enum Screens {
    static let all: [(String, () -> AnyView)] = [
        ("00-record", { AnyView(RecordScreen()) }),
        ("01-people", { AnyView(PeopleScreen()) }),
        ("02-person-details", { AnyView(PeopleScreen(expanded: true, scroll: 282)) }),
        ("02b-person-menu", { AnyView(PeopleScreen(menuOpen: true)) }),
        ("03-transcript", { AnyView(TranscriptScreen()) }),
        ("04-review-sheet", { AnyView(ReviewSheetScreen()) }),
        ("05-settings", { AnyView(SettingsScreen()) }),
        ("05b-settings-menu", { AnyView(SettingsScreen(menuOpen: true)) }),
        ("06-first-run", { AnyView(EmptyPeopleScreen()) }),
        ("07-building", { AnyView(BuildingPeopleScreen()) }),
        ("08-needs-more-audio", { AnyView(NeedsAudioScreen()) }),
        ("09-review-same-person", { AnyView(ReviewQueueScreen(kind: .samePerson)) }),
        ("10-review-sound-alike", { AnyView(ReviewQueueScreen(kind: .soundAlike)) }),
    ]
}
