import Foundation

/// What a board starts with.
struct Seed {
    struct Event {
        var ticketID: String?
        var actor: Actor
        var kind: Activity.Kind
        var text: String
        var at: Date
    }

    var agents: [Agent] = []
    var lanes: [TicketStatus: [Ticket]] = [:]
    /// By ticket.
    var flows: [String: FlowState] = [:]
    /// Oldest first.
    var history: [Event] = []
    var settings = FactorySettings()
    var nextNumber = 1

    /// A new project: the crew, no tickets, and nobody starts anything before the user does.
    static func fresh(_ now: Date) -> Seed {
        var seed = Seed(agents: crew())
        seed.settings.autopilot = false
        seed.settings.maxParallel = 2
        return seed
    }

    static func crew() -> [Agent] {
        // None of them has a model of its own, or the app's default would count for nobody
        func member(_ name: String, _ role: AgentRole, _ color: JellyColor, _ shape: JellyShape, _ accessory: JellyAccessory) -> Agent {
            Agent(id: name.lowercased(), name: name, role: role, look: JellyLook(color: color, shape: shape, accessory: accessory))
        }
        return [
            member("Wobble", .lead, .lemon, .cube, .cap),
            member("Dollop", .worker, .cherry, .drop, .sprout),
            member("Squish", .worker, .mint, .bean, .headphones),
            member("Pudding", .worker, .mocha, .bun, .bow),
            member("Fizz", .worker, .grape, .gumdrop, .antenna),
            member("Plop", .worker, .berry, .drop, .star),
            member("Quiver", .worker, .taffy, .cube, .shades),
            member("Tumble", .worker, .peach, .bean, .headband),
            member("Custard", .reviewer, .biscuit, .bun, .glasses),
            member("Aspic", .reviewer, .pebble, .gumdrop, .crown),
        ]
    }
}
