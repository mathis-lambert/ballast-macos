import BallastCore
import Foundation

/// The clients, projects and recent sessions the rules read to turn a client into a project: the same client
/// gives the same project wherever it is decided (a start proposal, a commit's review, a typed client name).
public struct ProjectCatalog: Sendable {
    public let projects: [Project]
    public let clients: [Client]
    public let recent: [TimeEntry]
    private let clientOf: [UUID: UUID]

    public init(projects: [Project], clients: [Client], recent: [TimeEntry]) {
        self.projects = projects
        self.clients = clients
        self.recent = recent
        clientOf = Dictionary(projects.map { ($0.id, $0.clientId) }, uniquingKeysWith: { first, _ in first })
    }

    public func client(ofProject id: UUID) -> UUID? { clientOf[id] }

    /// The project a target starts: its own, or the client's usual one (`QuickEntry.project(ofClient:)`). Never an
    /// archived one: the server refuses its sessions.
    public func project(for target: Target) -> UUID? {
        switch target {
        case .project(let id): projects.contains { $0.id == id && !$0.archived } ? id : nil
        case .client(let id): QuickEntry.project(ofClient: id, projects: projects, recent: recent)
        }
    }

    /// The project a title names ("Ellie review"), among a client's active projects when one is given; for a
    /// client, its usual project when the title names none.
    public func project(named title: String, client: UUID?) -> UUID? {
        let candidates = projects.filter { !$0.archived && (client == nil || $0.clientId == client) }
        let named = QuickEntry.matchProject(
            title.split(separator: " ").map(String.init), projects: candidates,
            clients: clients.filter { client == nil || $0.id == client }, recent: recent
        ).0
        return named ?? client.flatMap { project(for: .client($0)) }
    }
}
