import AppIntents
import CoreDocuments
import Foundation

/// What a shortcut says when it cannot run.
enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case notReady, noExports, noRoute

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Open EZ/PZ and sign in first."
        case .noExports: "Exports are not turned on for this account."
        case .noRoute: "That route is not open in EZ/PZ any more."
        }
    }
}

/// *Send mission to ForeFlight* (docs/IOS_PLAN.md §3.6): EZ/PZ opens at the sheet, with what is to go as it was last chosen. Nothing is
/// sent by the shortcut itself: what leaves the device is the person's tap on *Send*.
struct SendMissionIntent: AppIntent {
    static let title: LocalizedStringResource = "Send mission to ForeFlight"
    static let description = IntentDescription("Opens EZ/PZ ready to send the open mission to ForeFlight as one content pack.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Dependency private var services: AppServices

    @MainActor func perform() async throws -> some IntentResult {
        try await services.readyForShortcut()
        services.asked = .mission
        return .result()
    }
}

/// *Open route in ForeFlight*: one route of the sets open in EZ/PZ, by ForeFlight's own link; without ForeFlight on this device its GPX goes
/// to the share sheet.
struct OpenRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "Open route in ForeFlight"
    static let description = IntentDescription("Opens a route that is open in EZ/PZ on ForeFlight's map.")
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Route") var route: RouteEntity
    @Dependency private var services: AppServices

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$route) in ForeFlight") }

    @MainActor func perform() async throws -> some IntentResult {
        try await services.readyForShortcut()
        guard let open = await services.routes.openRoutes().first(where: { $0.id == route.id }) else { throw ShortcutError.noRoute }
        services.asked = .route(open)
        return .result()
    }
}

/// A route as Shortcuts lists it: its name and its set's. Asked for when the person picks one, and never given to Spotlight or Siri ahead of
/// time: a plan's names stay in the app.
struct RouteEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Route"
    static let defaultQuery = RouteQuery()

    let id: String
    let name: String
    let set: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(set)") }
}

struct RouteQuery: EntityQuery {
    @Dependency private var services: AppServices

    @MainActor func entities(for ids: [String]) async throws -> [RouteEntity] { try await all().filter { ids.contains($0.id) } }

    @MainActor func suggestedEntities() async throws -> [RouteEntity] { try await all() }

    @MainActor private func all() async throws -> [RouteEntity] {
        try await services.readyForShortcut()
        return await services.routes.openRoutes().map { RouteEntity(id: $0.id, name: $0.name, set: $0.set) }
    }
}

/// The two in Shortcuts and Spotlight without the person setting anything up.
struct EzpzShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SendMissionIntent(),
            phrases: ["Send mission to ForeFlight with \(.applicationName)", "Send my \(.applicationName) mission to ForeFlight"],
            shortTitle: "Send to ForeFlight", systemImageName: "airplane")
        AppShortcut(
            intent: OpenRouteIntent(), phrases: ["Open a \(.applicationName) route in ForeFlight"], shortTitle: "Open route in ForeFlight",
            systemImageName: "point.topleft.down.to.point.bottomright.curvepath")
    }
}
