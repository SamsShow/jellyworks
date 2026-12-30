# Jellyworks architecture

A native Mac app: a local software factory. A board where small jelly characters,
each one a coding agent, pick up tickets, work on them, get them reviewed and open pull
requests. The user merges. Swift, SwiftUI and Core Animation. No web view, no server, no dependencies.

## Layout

```
Sources/Core      no UI: the shared types (Project, Runner, Model), the engine, storage
  Git/            git, GitHub, the check command and the fence around them
  Claude/         the Claude CLI: prompts, permissions, processes, streams
Sources/Dev       scripted agents and a sample board, for tests, pictures and traces. Never in the app
  Screens/        the --snapshot and --trace options
Sources/App       the app: Contracts.swift, App entry, theme
  Jelly/          the characters, drawn with Core Animation layers
  Project/        the welcome screen, choosing a folder, switching projects
  Board/          lanes, cards, sidebar, top bar, ticket panel, dialogs, settings
  Stage/          flights, carried cards, confetti
  Stage/Maths/    pure flight maths, no UI, tested
Tests/            one test program with its own @main
scripts/          flags.sh, check.sh, build-app.sh
```

One module, compiled with `swiftc` (Command Line Tools only, no Xcode). Swift 6 mode
with the main actor as the default isolation. Storage writes happen off the main actor.

## The engine: `Factory`

One `Factory` is the board of one project and owns the truth. Views read it and call it. It lives in
`Factory.swift` (what the board knows) and `Factory+*.swift` (the rules, by subject). It reaches the
world only through two protocols, so tests can stand in for both:

- `AgentRunner` does an agent's work. `ClaudeRunner` in the app, `ScriptedRunner` in tests.
- `Workshop` is git, GitHub and the project's check command. `GitWorkshop` in the app. Agents never
  get to it.

```swift
@Observable final class Factory {
    init(project: Project, dataFolder: URL, workshop: any Workshop, runner: any AgentRunner,
         clock: any WallClock, seed: (Date) -> Seed)

    // What there is
    var project, agents, activity, settings, mergedTotal, parked
    func lane(_ status: TicketStatus) -> [Ticket]      // observed per lane, merged is newest first
    func ticket(_ id: String) -> Ticket?
    func agent(_ id: String) -> Agent?
    func activity(for ticketID: String) -> [Activity]
    func performer(of ticket: Ticket) -> Agent?        // the worker, or the reviewer in review
    func brain(for ticket: Ticket) -> Brain            // ticket over agent over app default

    // What waits
    func need(of ticket: Ticket) -> Need?              // why it waits for the user
    var waitingForUser: [Ticket]                       // questions first
    var limitedUntil: Date?, isLimited: Bool           // the plan's limit

    // Tickets
    func createTicket(title:details:labels:priority:agentID:brain:) -> Ticket
    func edit(_ ticket: Ticket, _ change: (Ticket) -> Void)
    func canReassign(_ ticket: Ticket) -> Bool
    func move(_ id: String, to: TicketStatus, before: String?)
    func refusal(_ id: String, to: TicketStatus) -> String?       // why it cannot go there
    func canStart(_ ticket: Ticket) -> Bool,            start(_ id: String, with: String?)
    func canStop(_ ticket: Ticket) -> Bool,             stop(_ id: String)
    func canApprove(_ ticket: Ticket) -> Bool,          approve(_ id: String)
    func canBringUpToDate(_ ticket: Ticket) -> Bool,    bringUpToDate(_ id: String)
    func sendBack(_ id: String, notes: String)
    func answer(_ id: String, _ text: String)
    func answer(_ id: String, isAllowed: Bool)          // for a question that asks permission
    func compact(_ id: String)
    func skipCheck(_ id: String), letAgentFixCheck(_ id: String)  // when the check fails
    func publishAnyway(_ id: String)                    // after the question about what a push could start
    func closeTicket(_ id: String)                      // done without a merge
    func tryClaudeAgain()
    func whatDeletingMeans(_ id: String) -> [String],   deleteTicket(_ id: String)

    // Merging
    func mergeRequest(for id: String) -> MergeRequest?  // what the dialog asks about
    func mergeRefusal(for id: String) -> String?        // why it cannot be merged now
    func merge(with permit: consuming MergePermit)
    var merging: Set<String>
    func checkGitHub()

    // Agents, settings, closing
    func createAgent(name:role:cli:look:brain:) -> Agent
    func edit(_ agent: Agent, _ change: (Agent) -> Void)
    func deleteAgent(_ id: String) -> Bool              // false for the last lead
    func lookAtBaseAgain(_ id: String)                  // GitHub is asked again, nothing is allowed by it
    func useDefaultForEverybody()                       // no agent has a model of its own any more
    func updateSettings(_ change: (inout FactorySettings) -> Void)
    func updateProject(_ new: Project)
    var agentsAtWork: Int                               // for the question before quitting
    func flush()
    func close() async                                  // wait for it before opening the project again

    var isWatched: Bool                                 // false asks GitHub less often
    var willMove: ((Ticket, _ to: TicketStatus, _ by: Actor) -> Void)?   // the old card is still there
    var didChange: (() -> Void)?                        // a jelly may have to move
}
```

`ProjectStore` holds the list of projects and which one was open last.

How it works inside:

- Every change goes through `act`. At its end `dispatch` hands out whatever can go on, so nothing has
  to remember to start the next thing, and doing it twice is harmless.
- `FlowState` is saved with each ticket: the open `Step` (update, commit, check, compare, publish), files
  that conflict in an open merge, the notes
  for the worker, the counts of rounds and failures, and whether it is approved or merged. A step is
  written down before it begins and is safe to do twice, so a quit or a crash only repeats it.
- What the workshop does for one ticket happens one thing after another. Each answer first checks
  that the ticket still waits for it. `learn` keeps facts, such as a pull request that was opened,
  also when nobody waits any more.
- An agent's last word (`done`, `changesRequested`, `failed`, `limited`) means that its processes are
  gone. The engine then only lets go of the run and calls `stop()` for runs that it ends itself. Those
  take a moment to go, so what the workshop does next for that ticket waits for `RunHandle.ended()`.

## The window: `Lobby` and `Session`

`Lobby` knows which project is open and does everything about getting to another one. A `Session` is
one open project: its `Factory`, its `UIState` and its `CardDrag`. Views get those from the
environment, through `.session(_:)`, so nothing of one project can be left over in the next.

- `MainView` shows the welcome screen, "closing", or the board, each session with an identity of its own.
- `look(at:)` reads a folder with `FolderInspector`, off the main actor, and sets `found`. The sheets in
  `FoundSheet.swift` show it. A project that is known already opens at once.
- `open` asks first when agents are at work. `go(to:)` waits for `Factory.close()`, which ends the agents,
  before the next session begins. `closeForGood()` does the same before the app quits.
- One `GitWorkshop` and one `ClaudeRunner` serve all sessions, because they remember what is going on.
- Model, thinking and compacting are the same for all projects. `SavedChoices` keeps them, and the lobby
  puts them into the settings of the open board.

## What needs the user

`Factory.need(of:)` and `Ticket.question` say why a ticket waits. The card shows it (`CardAsk`), and the
panel shows all of it (`QuestionBox`, `NeedBox`). Cards with a question get their height from the words alone,
in `CardFace.height`, because lanes place cards without drawing them.

A yes that counts, to a permission or a merge, is a `SafeButton`. No key presses it. It takes a click only
when it has been in the same place, about the same thing, for 0.7 s, and never the click that brings the
window to the front. VoiceOver can press it. A command that does not fit on the card has no Allow there,
only "Read it all".

## Life of a ticket

1. `todo`. The user (Start, or a drag to Working) or autopilot gives it to a worker, who is
   `fetching` it for about 1.6 s while the ticket gets its own worktree and branch.
2. `working`, carried there by the worker: planning, editing, testing. The agent may ask: `waiting`,
   for as long as it takes.
3. The agent is done. The app commits what is there and runs the project's check command. A failed
   check goes back to the same conversation, after three in a row to the user. No change at all
   waits for the user with the agent's words.
4. `review`. The worker carries it over and goes home. A reviewer reads the diff. Changes go back to
   the worker, after three rounds to the user. The user can `approve` instead of a reviewer at any
   time once the work is saved and checked.
5. Approved. The app pushes the branch and opens the pull request, or updates it. Without GitHub
   there is nothing to push. `Need.startsOnServer` asks before a push that could start something harmful on
   GitHub. With `FlowState.asksAboutBase` it is about the project's base and not about the change. The ticket is `approved` with `Need.merge`: ready, and the user's turn.
6. When GitHub reports a conflict, or the user asks, the newest base is merged into the ticket's
   branch. If that is clean, the check runs, the pull request is updated and the ticket is ready
   again. If files conflict, they keep their markers and the worker gets their names. The app commits
   nothing while markers are left, and the result is checked and reviewed again. The app begins this
   by itself once per conflict, and not while paused.
7. Merged for real, after the user's yes or by somebody on GitHub. Only then the lead walks over and
   carries the card to `merged`, and the worktree is removed if its work is safe elsewhere.

Something that fails is tried again after one and after five minutes. After that the user decides. What only
the user can put right, such as signing in to GitHub, goes to the user at once (`WorkshopError.needsUser`).
When Claude itself cannot work (`trouble`), nobody starts anything new until the user tries again, or until a
conversation that began after the failed one gets an answer.
The user can drag a card to any lane but Merged, stop it, or send it back with notes. That ends
whatever run was on it, and what was asked for before no longer counts.

## The merge rule

Agents can only open pull requests. `Workshop.merge` needs a `MergePermit`, and only
`MergeDesk.userSaidYes` makes one. Only the button in `Board/MergeDialog.swift` calls that, once per
yes. Dragging to Merged, Approve and merge and Command Shift M only open the dialog, and the card
stays where it was. If the branch, the base or the commit changed since the user looked, the permit
is refused. Nothing else merges: not autopilot, approving, bringing up to date, a restart or polling. `Tests/MergeTests.swift`
tries every call on the board and searches the sources.

## Claude controls

- Model, thinking and auto-compact have an app default (`settings.brain`).
- An agent can override model and thinking. A ticket can override both again.
- `Ticket.context` shows how full the conversation is. The numbers come from the runner.
- Compact can be asked for on a running ticket, or happens by itself at `compactAt`.
- Changing model or thinking during a run goes through `RunHandle.use`.

## Animation is derived, never commanded

An agent's place follows from `agent.ticketID`: set means "at that card", nil means
"at home", or out playing on the board while nobody needs it. The stage compares that
with where the jelly is and flies it there. An interrupted flight fixes itself on the
next comparison.

## Performance budget (M4, 60 cards, 10 agents)

- Loops run in the render server as Core Animation, not in per-frame Swift code.
- A display link runs only while something is flying.
- Under 3% CPU when the board is visible and nothing flies. Close to 0% when hidden.
- No dropped frames with 8 flights at once.
- A status tick redraws one line on one card, never the board. What ticks reads the model
  by itself (`TickView` in Board/Ticking.swift), so SwiftUI lays out nothing for it.
- Under 150 MB of memory. Opens in under a second.

## More

[REAL-AGENTS.md](REAL-AGENTS.md) has the reasons behind all this: the merge rule, the fence around
an agent, memory, and the CLI as it was tested.
