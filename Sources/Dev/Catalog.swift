/// Sample work: what a ticket says and which files its run touches. For tests and pictures only.
struct TicketSpec {
    let title: String
    let labels: [TicketLabel]
    let priority: Priority
    let files: [String]
    let about: String
    let done: [String]

    init(_ title: String, _ labels: [TicketLabel], _ priority: Priority, _ files: [String], _ about: String, _ done: [String]) {
        self.title = title
        self.labels = labels
        self.priority = priority
        self.files = files
        self.about = about
        self.done = done
    }

    var details: String { "\(about)\n\nDone when:\n" + done.map { "- \($0)" }.joined(separator: "\n") }
}

enum Catalog {
    /// The files a scripted run pretends to edit. Tickets the user wrote fall back to their label.
    static func files(for ticket: Ticket) -> [String] {
        if let known = filesByTitle[ticket.title] { return known }
        return switch ticket.labels.first ?? .feature {
        case .bug: ["app/state.ts", "ui/view.tsx", "tests/regression.test.ts"]
        case .feature: ["app/feature.tsx", "api/routes.ts", "hooks/use-feature.ts"]
        case .infra: ["scripts/build.ts", "config/env.ts", "lib/runtime.ts"]
        }
    }

    private static let filesByTitle = Dictionary(
        uniqueKeysWithValues: (todo + working + review + merged).map { ($0.title, $0.files) })

    static let todo: [TicketSpec] = [
        TicketSpec("Fix search that trips on accents", [.bug], .high, ["search/fold.ts", "search/query.ts", "search/index.ts"],
            "Searching for cafe does not find a note called café, and the other way round fails too. We compare the raw letters. Fold accents away in the index and in the query, and keep the original text for showing results.",
            ["Both spellings find both notes.", "Results still show the accents.", "A test covers French, Polish and Vietnamese."]),
        TicketSpec("Split the logs by service", [.infra], .medium, ["ops/logs.ts", "config/logging.ts"],
            "Every service writes to one stream, so finding one failed request means reading past thousands of others. Give each service its own stream and put the request id on every line. Old dashboards should keep working for a month.",
            ["Each service can be read by itself.", "A request can be followed across services by its id.", "Existing dashboards still load."]),
        TicketSpec("Fix drafts that show up twice", [.bug], .high, ["drafts/store.ts", "drafts/tabs.ts"],
            "With the app open in two tabs, each one saves its own copy of the same draft. The next day there are two, and nobody knows which one is newer. Agree on one tab that saves, and let the others follow it.",
            ["Two open tabs leave one draft behind.", "Closing the saving tab hands the job to another one.", "Nothing typed in either tab is lost."]),
        TicketSpec("Sign out everywhere", [.feature], .medium, ["auth/sessions.ts", "auth/revoke.ts", "settings/security.tsx"],
            "Someone who loses a laptop has no way to end the session on it. Add a list of signed in devices to the security page, with a button for each and one for all of them. The device in your hand should stay signed in.",
            ["Every device shows its name and when it was last used.", "A device that is signed out loses access within a minute.", "Changing the password offers to do this too."]),
        TicketSpec("Rooms with a closing date", [.feature], .medium, ["rooms/closing.ts", "api/rooms.ts", "rooms/header.tsx"],
            "Rooms for events and trials stay around for years after they are over. Let the owner pick a day on which the room becomes read only. Everyone in it should hear about that a week before.",
            ["The header shows how many days are left.", "After that day people can read but not write.", "The owner can move the date or open the room again."]),
        TicketSpec("One list of error codes", [.infra], .medium, ["api/errors.ts", "lib/error-codes.ts", "scripts/check-errors.ts"],
            "The same problem has three different codes, depending on which endpoint you ask. Collect all of them in one file with a sentence on what each means. The build should fail when somebody makes up a new one elsewhere.",
            ["Every endpoint takes its codes from the list.", "The help page is made from the same list.", "An unknown code fails the build."]),
        TicketSpec("Load old messages in chunks", [.infra], .high, ["history/pages.ts", "history/loader.tsx", "hooks/use-history.ts"],
            "Opening a room with five years of messages asks for all of them at once and freezes the page. Ask for a hundred at a time, and fetch the next hundred shortly before they are needed. Jumping to a date has to keep working.",
            ["The largest room opens in under half a second.", "Scrolling up never shows a gap.", "Jumping to a date loads only what is around it."]),
        TicketSpec("Welcome note for new members", [.feature], .low, ["members/welcome.ts", "members/note.tsx"],
            "New people land in a busy room and do not know what it is for. Let the owner write a short note that greets each person once. It should link to the three things worth reading first.",
            ["Everybody sees the note once and can find it again later.", "Rooms without a note show nothing.", "Changing the note does not greet everybody again."]),
        TicketSpec("Bring back a deleted file", [.feature], .medium, ["files/trash.ts", "files/trash-view.tsx"],
            "Deleting a file is final today, and support gets asked for one back nearly every week. Move deleted files to a bin for 30 days. The owner of the file or of the room can put it back where it was.",
            ["A file comes back to the same place with its comments.", "The bin empties itself after 30 days.", "Files in the bin do not show up in search."]),
        TicketSpec("Resize the side panel", [.feature], .low, ["layout/panel.tsx", "layout/resize.ts"],
            "The side panel is too narrow for tables and too wide for small screens. Let people drag its edge and remember the width for each device. A double click should bring back the normal size.",
            ["The width is the same after a restart.", "The panel never covers more than half of the window.", "It can be resized with the keyboard as well."]),
        TicketSpec("Remove locations from photos", [.infra], .medium, ["media/strip.ts", "workers/photos.ts"],
            "Photos from a phone carry the place where they were taken, and we pass that on to everybody. Take it out when a photo is uploaded. Keep the rotation, or half of the photos will end up on their side.",
            ["No uploaded photo has a location in it.", "Photos still show the right way up.", "Older photos are cleaned in the background."]),
        TicketSpec("Fix menu under the keyboard", [.bug], .low, ["mobile/menu.tsx", "mobile/viewport.ts"],
            "On phones the message menu opens behind the keyboard, so the last two items cannot be tapped. The menu measures the whole screen and not the part you can see. Use the visible height and close the keyboard if that is not enough.",
            ["Every item can be reached on the smallest phone we support.", "The text you were typing is still there afterwards.", "Turning the phone moves the menu along."]),
        TicketSpec("Approve new members", [.feature], .high, ["members/requests.ts", "api/requests.ts", "settings/requests.tsx"],
            "Three customers want a person to say yes before anybody joins. Put new people in a waiting list and tell the admins. Turning the option on should not affect people who are already in.",
            ["Admins can accept or decline with one click.", "Somebody who waits sees a clear page and not an error.", "Requests older than two weeks are closed politely."]),
        TicketSpec("Fix calls that never hang up", [.bug], .high, ["calls/session.ts", "calls/use-call.ts"],
            "When the last person loses their connection, the call stays open and keeps the microphone light on. The server waits for a goodbye that never comes. End the call after half a minute of silence from everybody.",
            ["An abandoned call ends within 30 seconds.", "A short drop in the connection does not end it.", "The microphone is released every time."]),
        TicketSpec("Scan uploads for secrets", [.infra], .urgent, ["security/scan.ts", "security/rules.ts", "jobs/scan.ts"],
            "People paste keys and passwords into shared files without noticing. Check new uploads for the common kinds and warn the person who uploaded them before anybody else sees the file. Never write the secret itself to a log.",
            ["The twenty most common kinds of key are found.", "Only the uploader sees the warning.", "Logs name the rule and never the value."]),
        TicketSpec("Fix save button that stays grey", [.bug], .low, ["forms/dirty.ts", "settings/room.tsx"],
            "Changing only the description of a room leaves the save button grey. The form compares every field except that one. Compare the whole form, so that the next new field cannot be forgotten.",
            ["Any change lights up the button.", "Undoing the change turns it grey again.", "All settings pages use the same check."]),
        TicketSpec("Run reports on a second database", [.infra], .medium, ["db/replica.ts", "reports/run.ts", "api/reports.ts"],
            "The monthly report reads so much that everybody notices when it runs. Send reports to a read only copy of the database. If the copy is more than a minute behind, wait instead of showing old numbers.",
            ["Reports never touch the main database.", "Each report says how fresh its numbers are.", "A copy that is down gives a clear message."]),
        TicketSpec("Birthdays in the member list", [.feature], .low, ["members/birthday.ts", "profile/birthday.tsx"],
            "Teams that work apart keep missing birthdays. Let people add a day and a month to their profile, never the year. Show a small cake next to the name on that day.",
            ["It is off until somebody fills it in.", "The day follows the person's own time zone.", "Nobody gets a notification about it."]),
        TicketSpec("Reading view for long notes", [.feature], .medium, ["notes/reader.tsx", "notes/outline.ts"],
            "Long notes are hard to read with all the editing tools around them. Add a calm view with wider lines, larger text and an outline at the side. The link to it should open the same view for others.",
            ["The outline follows along while you scroll.", "It works for notes you may not edit.", "Printing uses the same layout."]),
        TicketSpec("Fix tables copied from Excel", [.bug], .medium, ["editor/tables.ts", "editor/clipboard.ts"],
            "A table from Excel arrives as one long line with tabs in it. The clipboard holds both plain text and a table, and we take the first one we find. Prefer the table, and fall back to splitting on tabs.",
            ["Rows and columns arrive as they were.", "Empty cells stay empty and are not dropped.", "Numbers keep the format you saw in Excel."]),
        TicketSpec("Measure page loads by country", [.infra], .medium, ["metrics/pages.ts", "metrics/beacon.ts"],
            "The app feels fast here, and we do not know how it feels anywhere else. Measure how long the first page takes and send that with the country only. No addresses, no names and nothing that points to a person.",
            ["A chart shows the slowest ten countries.", "Nothing personal is sent or stored.", "Measuring adds under 2 KB to the page."]),
        TicketSpec("Quote part of a message", [.feature], .low, ["chat/quote.ts", "chat/selection.tsx"],
            "Answering one sentence in a long message means quoting all of it. When some of the text is selected, quote only that. The quote should still lead back to the whole message.",
            ["Selecting text and pressing R quotes the selection.", "A click on the quote opens the original message.", "Links and code inside a quote keep working."]),
    ]

    static let working: [TicketSpec] = [
        TicketSpec("Send missed events again", [.infra], .high, ["events/replay.ts", "api/events.ts", "settings/events.tsx"],
            "When a customer's server is down for an hour, the events from that hour are gone. Keep them for three days and offer a button that sends them again. They should arrive in the order in which they happened.",
            ["Events can be sent again for any hour of the last three days.", "Each one carries the same id as the first time.", "Sending again never slows down new events."]),
        TicketSpec("Release notes from merges", [.infra], .medium, ["ci/notes.ts", "jobs/release.ts"],
            "Writing release notes takes an hour every week, and something is always missing. Collect the merged changes since the last release and group them by label. A person still edits the text before it goes out.",
            ["Every merged change is listed once.", "The draft is ready a minute after a release.", "Changes marked as internal are left out."]),
        TicketSpec("Fix lost photos on Android", [.bug], .urgent, ["media/android.ts", "chat/attach.tsx"],
            "Choosing a photo on some Android phones sends an empty message. The gallery gives us an address that is only valid for a moment, and we read it too late. Copy the photo as soon as it is chosen.",
            ["Photos arrive from Google Photos and from Samsung's gallery.", "Large photos show their progress.", "A photo that cannot be read says so."]),
        TicketSpec("Public page for the roadmap", [.feature], .medium, ["roadmap/page.tsx", "api/roadmap.ts", "roadmap/access.ts"],
            "People keep asking what comes next, and we answer by hand. Add a public page that shows the items we choose, in three columns. Anybody can vote, and nothing else about the project should show.",
            ["Items are private until somebody shares them.", "One person has one vote for each item.", "The page loads without signing in."]),
    ]

    static let review: [TicketSpec] = [
        TicketSpec("Slow down password guessing", [.infra], .urgent, ["auth/guard.ts", "api/sign-in.ts"],
            "Somebody tried 40,000 passwords last night, and nothing slowed them down. Make each wrong try wait a little longer than the last one, for each account and each address. Real people who mistype twice should not notice.",
            ["Ten wrong tries lead to a wait of a minute.", "A right password starts the count over.", "The owner of the account gets one email about it."]),
        TicketSpec("Remove old preview servers", [.infra], .medium, ["ops/prune.ts", "scripts/previews.ts"],
            "Every branch gets a preview server, and nobody ever turns one off. We pay for 90 of them and use about six. Remove those whose branch is merged or has been quiet for two weeks.",
            ["Previews go away a day after their branch is merged.", "A label keeps one alive for longer.", "Opening an old link offers to build it again."]),
        TicketSpec("Reopen closed tabs", [.feature], .medium, ["tabs/history.ts", "tabs/restore.ts"],
            "Closing the wrong tab means finding your way back by hand. Remember the last ten closed tabs and bring them back with the shortcut that browsers use. Their scroll position should come back too.",
            ["Pressing the shortcut twice brings back two tabs.", "A tab returns to its old place in the bar.", "Tabs for deleted pages are skipped."]),
    ]

    static let merged: [TicketSpec] = [
        TicketSpec("Fix videos stuck at zero", [.bug], .high, ["player/load.ts", "media/range.ts"], "Some videos showed a picture and never started. The server sent the whole file when the player asked for a part of it, and now it sends that part.", ["Videos start in Safari and on older phones.", "Skipping ahead no longer loads what is in between."]),
        TicketSpec("One place for icon sizes", [.infra], .low, ["ui/icons.ts", "ui/sizes.ts"], "Icons came in eleven sizes, most of them by accident. There are now three, and every screen uses them.", ["No component sets its own icon size.", "Icons stay sharp on every screen."]),
        TicketSpec("Quiet hours", [.feature], .medium, ["notify/hours.ts", "notify/settings.tsx"], "Messages from other time zones woke people up. Everybody can now choose the hours in which nothing makes a sound.", ["Messages still arrive, only without a sound.", "The hours follow you when you travel."]),
        TicketSpec("Faster member lookup", [.infra], .medium, ["members/lookup.ts", "db/members.ts"], "Finding a colleague in a company of 20,000 took two seconds. Names are now indexed by their first letters.", ["Results show up while you type.", "Nicknames are found as well."]),
        TicketSpec("Fix dates in Arabic", [.bug], .high, ["lib/dates.ts", "ui/date.tsx"], "Dates in Arabic mixed two kinds of digits and read backwards. They now use the system's own format for the language.", ["Dates read correctly in all our languages.", "Exports keep one fixed format."]),
        TicketSpec("Merge duplicate contacts", [.feature], .medium, ["contacts/merge.ts", "contacts/review.tsx"], "The same person could be in the list three times with three phone numbers. Likely duplicates are now shown side by side and can be joined.", ["Nothing is merged without a click.", "A merge can be undone for a week."]),
        TicketSpec("Open files without a network", [.feature], .medium, ["files/offline.ts", "files/store.ts"], "On a train you could see your files but not open them. Files you star are now kept on the device.", ["Starred files open in flight mode.", "Changes are sent once you are back online."]),
        TicketSpec("Filter a room by person", [.feature], .medium, ["chat/filter.ts", "chat/people.tsx"], "Finding what one person said last month took a lot of scrolling. A room can now show the messages of one person only.", ["The filter keeps the dates in between.", "One click shows everything again."]),
        TicketSpec("Fold very long messages", [.feature], .low, ["chat/fold.ts", "chat/message.tsx"], "One pasted log could fill the room for everybody. Messages over 40 lines are now folded, with a button to open them.", ["Search opens a folded message by itself.", "Your choice is remembered for each message."]),
        TicketSpec("Add events from a calendar file", [.feature], .medium, ["import/ics.ts", "import/review.tsx"], "Moving a year of events by hand took a whole day. The importer reads a calendar file and shows what it found first.", ["Repeated events stay together.", "Nothing is saved until you confirm."]),
        TicketSpec("Fix orders that were sent twice", [.bug], .medium, ["forms/submit.ts", "ui/button.tsx"], "A quick double click sent the form two times. The button now waits for the answer, and the server ignores a second copy.", ["Two clicks make one order.", "The button comes back after an error."]),
        TicketSpec("Shrink the web bundle", [.infra], .medium, ["config/bundle.ts", "app/routes.ts"], "The first load shipped the whole editor to people who only read. The editor now loads when it is needed.", ["The first load is under 180 KB.", "The editor opens without a visible delay."]),
        TicketSpec("Fix time zone in digests", [.bug], .high, ["digest/send.ts", "lib/time.ts"], "Daily digests used the server's time zone, so some people got them at 3 in the morning. They now follow each person's own setting.", ["Digests arrive at 8 in the morning local time.", "Daylight saving changes are covered by a test."]),
        TicketSpec("Pin important threads", [.feature], .low, ["chat/pins.ts", "chat/header.tsx"], "Key decisions got buried in long channels. Anyone can now pin up to 10 threads to the top of a channel.", ["Pins show in the order they were added.", "Unpinning asks for no confirmation but can be undone."]),
        TicketSpec("Health check endpoint", [.infra], .medium, ["api/health.ts", "ops/probe.ts"], "The load balancer only knew whether the process was alive. The new endpoint also checks the database and the queue.", ["A dead database marks the server as not ready.", "The check answers in under 50 ms."]),
        TicketSpec("Fix flaky login test", [.bug], .medium, ["tests/login.spec.ts", "tests/helpers.ts"], "The login test failed about once in 20 runs because it did not wait for the redirect. It now waits for the page and not for a fixed time.", ["200 runs in a row pass.", "No fixed waits are left in the login tests."]),
        TicketSpec("Keyboard shortcut sheet", [.feature], .low, ["help/shortcuts.tsx", "lib/keys.ts"], "We have 30 shortcuts and nobody knew them. Pressing the question mark now shows them all, grouped by screen.", ["The sheet is built from the real key map.", "It shows Mac or Windows keys as fits."]),
        TicketSpec("Stricter upload checks", [.infra], .urgent, ["api/upload.ts", "media/sniff.ts"], "We trusted the file type the browser sent us. The server now reads the file itself and refuses anything that does not match.", ["A renamed script is refused.", "Common image and document types still work."]),
        TicketSpec("Fix duplicate reactions", [.bug], .low, ["chat/reactions.ts", "api/reactions.ts"], "Double tapping a reaction could count it twice. A unique rule in the database now makes that impossible.", ["One person counts once for each emoji.", "Existing duplicates were cleaned up."]),
        TicketSpec("Export a thread to PDF", [.feature], .low, ["export/pdf.ts", "export/template.tsx"], "Support needed a way to hand a conversation to a customer. A thread can now be saved as a clean PDF with names and times.", ["Images are included.", "A thread of 500 messages exports in under 10 seconds."]),
        TicketSpec("Upgrade to Node 22", [.infra], .medium, ["docker/base.ts", "ci/build.ts"], "Our old version stops getting security fixes soon. Everything now runs on Node 22, both locally and in production.", ["All services report version 22.", "No deprecation warnings at start."]),
        TicketSpec("Fix blank print view", [.bug], .low, ["ui/print.css", "layout/page.tsx"], "Printing a document gave one blank page because the scroll area had a fixed height. The print styles now let it grow.", ["All pages print in Chrome and Safari.", "The sidebar and toolbar stay off the paper."]),
        TicketSpec("Saved filters", [.feature], .medium, ["board/filters.ts", "board/filter-bar.tsx"], "People built the same filter every morning. Filters can now be saved with a name and shared with the team.", ["A saved filter has its own link.", "Changing a shared filter does not affect others until it is saved."]),
        TicketSpec("Alert on error spikes", [.infra], .high, ["ops/alerts.ts", "ops/errors.ts"], "We heard about an outage from a customer first. An alert now goes out when errors pass 3 times the normal rate for 5 minutes.", ["A test spike sends an alert within 6 minutes.", "The same problem does not alert twice in an hour."]),
    ]
}
