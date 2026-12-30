import Foundation

/// One interface for anything that can do an agent's work. The app uses `ClaudeRunner`. Tests and
/// the animation tools use a scripted one, which is not part of the app.
protocol AgentRunner: AnyObject {
    func start(_ job: RunJob, emit: @escaping (RunEvent) -> Void) -> any RunHandle
}

struct RunJob {
    enum Kind { case build, review }
    var kind: Kind
    var project: Project
    var place: Workplace
    var ticket: Ticket
    var agent: Agent
    /// Already resolved: ticket over agent over app default.
    var brain: Brain
    /// Set when a build carries on: review notes, a failed check, or words from the user.
    var notes: String?
    /// Reviews only: the change to read.
    var diff: String?
}

enum RunEvent: Sendable {
    /// `progress` is where the stage sits in the lane, not a measurement.
    case stage(Stage, line: String, progress: Double)
    /// The agent changed files, so the diff numbers are out of date.
    case touchedFiles
    case log(Activity.Kind, String)
    case session(String)
    case context(used: Int, window: Int)
    case compacting
    case compacted(before: Int, after: Int)
    /// The agent waits, for as long as it takes.
    case question(Question)
    /// The agent has read this message of the user, see `RunHandle.tell`.
    case heard(String)
    /// How much of the plan is used now.
    case plan(PlanUse)
    /// Tokens this run used since the last time it said so, without those that came from the cache.
    case spent(Int)
    /// The plan's limit is reached. The run has ended and can be resumed at that time.
    case limited(until: Date?)
    /// A build finished, or a review passed. The text is the agent's own summary.
    case done(String)
    /// Reviews only: send the ticket back to its worker.
    case changesRequested(String)
    case failed(String)
    /// The run has ended, and no other one would do better until the user has put something right, for example signed in.
    case blocked(String)
}

struct PlanUse: Equatable, Sendable {
    /// Of the window that is the fullest, 0 to 1.
    var fraction: Double
    /// Runs are paid for on top of the plan right now.
    var isPaidExtra = false
}

enum Answer: Equatable, Sendable {
    case text(String)
    /// For questions that ask for permission.
    case allow, deny
}

protocol RunHandle: AnyObject {
    /// Reply to the open question and carry on.
    func answer(_ answer: Answer)
    /// Something the user wants the agent to know. Read at its next step, and then the run says `heard`.
    func tell(_ text: String)
    /// Summarise the conversation so far to free up context, then carry on.
    func compact()
    /// Change model or thinking, from the agent's next step.
    func use(_ brain: Brain)
    /// The user turned "Approve commands by itself" on or off. A question that is open already stays open.
    func approveCommands(_ isOn: Bool)
    /// End the run and every process it started. Nothing is emitted after this returns.
    func stop()
    /// Returns when the last process of a stopped run is gone. That takes a moment, and until then it may still write.
    func ended() async
}

extension RunHandle {
    /// For runners without processes.
    func ended() async {}
    func approveCommands(_ isOn: Bool) {}
}
