import AgentsCredentials
import Foundation

struct DesktopProvider: Sendable, Identifiable {
  struct Profile: Sendable, Identifiable {
    let id: UUID
    let name: String
    let active: Bool
    let available: Bool
  }

  let id: ProviderID
  let pending: Bool
  let profiles: [Profile]
}

struct CredentialInventory: Sendable {
  let desktop: [DesktopProvider]?
  let cli: [ProfileSnapshot]?
  let executable: String?

  var pending: ProviderID? { desktop?.first(where: \.pending)?.id }
}

enum CredentialAction: Sendable, Equatable {
  case save(ProviderID)
  case use(ProviderID, DesktopProvider.Profile.ID, String)
  case rollback(ProviderID, recovery: Bool)
  case restore(ProviderID)
  case removeDesktop(ProviderID, DesktopProvider.Profile.ID, String)
  case cooldown(ProfileSnapshot)
  case clearCooldown(ProfileSnapshot)
  case removeCLI(ProfileSnapshot)

  var provider: ProviderID {
    switch self {
    case .save(let id), .use(let id, _, _), .rollback(let id, _), .restore(let id),
      .removeDesktop(let id, _, _):
      id
    case .cooldown(let row), .clearCooldown(let row), .removeCLI(let row): row.provider
    }
  }

  var cliProfile: ProfileSnapshot? {
    switch self {
    case .cooldown(let row), .clearCooldown(let row), .removeCLI(let row): row
    default: nil
    }
  }

  func allowed(in inventory: CredentialInventory) -> Bool {
    if let row = cliProfile {
      guard
        let current = inventory.cli?.first(where: {
          $0.registrationID == row.registrationID && $0.provider == row.provider
            && $0.profile == row.profile
        })
      else { return false }
      if case .removeCLI = self { return !current.activeLease }
      return true
    }
    guard let status = inventory.desktop?.first(where: { $0.id == provider }) else { return false }
    if let pending = inventory.pending { return self == .rollback(pending, recovery: true) }
    switch self {
    case .rollback(_, let recovery): return !recovery
    case .use(_, let id, let name):
      return status.profiles.contains { $0.id == id && $0.name == name && $0.available }
    case .removeDesktop(_, let id, let name):
      return status.profiles.contains { $0.id == id && $0.name == name }
    default: return true
    }
  }
}

// Require explicit guards at the writer boundary, even where Core supplies defaults.
protocol DesktopCredentialWriter {
  func save(_ provider: ProviderID, profile: String, force: Bool, hint: String?) throws
  func change(
    _ provider: ProviderID, _ change: AppChange, reload: Bool,
    expectedRegistrationID: UUID?, rollbackMode: AppRollbackMode
  ) throws
  func remove(_ provider: ProviderID, profile: String, expectedRegistrationID: UUID?) throws
}

protocol CLICredentialWriter {
  func cooldown(
    provider: ProviderID, profile: String, duration: TimeInterval, reason: String?,
    expectedRegistrationID: UUID?
  ) throws -> Date
  func clearCooldown(provider: ProviderID, profile: String, expectedRegistrationID: UUID?) throws
  func remove(provider: ProviderID, profile: String, expectedRegistrationID: UUID?) throws
}

extension AppCredentialOperations: DesktopCredentialWriter {}
extension CredentialOperations: CLICredentialWriter {}

struct CredentialRequest: Sendable, Identifiable {
  let id = UUID()
  let action: CredentialAction
  var name = ""
  var reload = false
  var minutes = 30

  func perform(
    desktop: () throws -> some DesktopCredentialWriter, cli: () throws -> some CLICredentialWriter
  ) throws {
    switch action {
    case .save(let provider):
      try desktop().save(provider, profile: name, force: false, hint: nil)
    case .use(let provider, let id, let profile):
      try desktop().change(
        provider, .use(profile), reload: reload, expectedRegistrationID: id, rollbackMode: .any)
    case .rollback(let provider, let recovery):
      try desktop().change(
        provider, .rollback, reload: reload, expectedRegistrationID: nil,
        rollbackMode: recovery ? .recoveryOnly : .ordinaryOnly)
    case .restore(let provider):
      try desktop().change(
        provider, .restore, reload: reload, expectedRegistrationID: nil, rollbackMode: .any)
    case .removeDesktop(let provider, let id, let profile):
      try desktop().remove(provider, profile: profile, expectedRegistrationID: id)
    case .cooldown(let row):
      _ = try cli().cooldown(
        provider: row.provider, profile: row.profile, duration: Double(minutes) * 60, reason: nil,
        expectedRegistrationID: row.registrationID)
    case .clearCooldown(let row):
      try cli().clearCooldown(
        provider: row.provider, profile: row.profile, expectedRegistrationID: row.registrationID)
    case .removeCLI(let row):
      try cli().remove(
        provider: row.provider, profile: row.profile, expectedRegistrationID: row.registrationID)
    }
  }
}

struct CredentialClient: Sendable {
  var desktop: @Sendable () throws -> [DesktopProvider]
  var cli: @Sendable () throws -> [ProfileSnapshot]
  var executable: @Sendable () -> String?
  var perform: @Sendable (CredentialRequest) throws -> Void
  var inspect: @Sendable (ProviderID) throws -> Bool

  static func live(environment: [String: String]) -> Self {
    @Sendable func profiles() throws -> CredentialOperations {
      try CredentialOperations(
        paths: CredentialPaths(environment: environment), environment: environment)
    }

    return Self(
      desktop: {
        let report = try AppCredentialOperations.live().status()
        return report.providers.map { status in
          DesktopProvider(
            id: status.provider, pending: status.pending,
            profiles: report.profiles.filter { $0.provider == status.provider }.map {
              .init(
                id: $0.registrationID, name: $0.profile, active: $0.active, available: $0.available)
            })
        }
      },
      cli: { try profiles().list() },
      executable: {
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return installedCLI(in: folders + ["/opt/homebrew/bin", "/usr/local/bin"])
      },
      perform: { try $0.perform(desktop: AppCredentialOperations.live, cli: profiles) },
      inspect: { provider in
        try AppCredentialOperations.live().doctor(provider: provider).allSatisfy {
          $0.outcome != .fail
        }
      })
  }

  static func installedCLI(in folders: [String]) -> String? {
    for folder in folders where folder.hasPrefix("/") {
      let url = URL(fileURLWithPath: folder).appendingPathComponent("agents")
        .resolvingSymlinksInPath()
      guard url.lastPathComponent == "agents",
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
        FileManager.default.isExecutableFile(atPath: url.path)
      else { continue }
      return url.path
    }
    return nil
  }

  func inventory() -> CredentialInventory {
    CredentialInventory(desktop: try? desktop(), cli: try? cli(), executable: executable())
  }

  func execute(_ request: CredentialRequest) -> CoreCompletion {
    let issue: CredentialIssue?
    do {
      try perform(request)
      issue = nil
    } catch let error as AppCredentialError {
      issue = .desktop(error)
    } catch CredentialError.registrationChanged {
      issue = .changed
    } catch CredentialError.profileBusy {
      issue = .busy
    } catch {
      issue = .unavailable
    }
    return CoreCompletion(
      disposition: issue == nil ? .completed : .failed, output: .credentials(inventory(), issue))
  }
}
