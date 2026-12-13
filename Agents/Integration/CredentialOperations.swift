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
      .removeDesktop(let id, _, _): id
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
      guard let current = inventory.cli?.first(where: {
        $0.registrationID == row.registrationID && $0.provider == row.provider && $0.profile == row.profile
      }) else { return false }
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

struct CredentialRequest: Sendable, Identifiable {
  let id = UUID()
  let action: CredentialAction
  var name = ""
  var reload = false
  var minutes = 30
}

struct CredentialClient: Sendable {
  var desktop: @Sendable () throws -> [DesktopProvider]
  var cli: @Sendable () throws -> [ProfileSnapshot]
  var executable: @Sendable () -> String?
  var perform: @Sendable (CredentialRequest) throws -> Void
  var inspect: @Sendable (ProviderID) throws -> Bool

  static func live(environment: [String: String]) -> Self {
    @Sendable func profiles() throws -> CredentialOperations {
      try CredentialOperations(paths: CredentialPaths(environment: environment), environment: environment)
    }

    return Self(
      desktop: {
        let report = try AppCredentialOperations.live().status()
        return report.providers.map { status in
          DesktopProvider(
            id: status.provider, pending: status.pending,
            profiles: report.profiles.filter { $0.provider == status.provider }.map {
              .init(id: $0.registrationID, name: $0.profile, active: $0.active, available: $0.available)
            })
        }
      },
      cli: { try profiles().list() },
      executable: {
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return installedCLI(in: folders + ["/opt/homebrew/bin", "/usr/local/bin"])
      },
      perform: { request in
        switch request.action {
        case .save(let provider):
          try AppCredentialOperations.live().save(provider, profile: request.name)
        case .use(let provider, _, let name):
          try AppCredentialOperations.live().change(provider, .use(name), reload: request.reload)
        case .rollback(let provider, _):
          try AppCredentialOperations.live().change(provider, .rollback, reload: request.reload)
        case .restore(let provider):
          try AppCredentialOperations.live().change(provider, .restore, reload: request.reload)
        case .removeDesktop(let provider, _, let name):
          try AppCredentialOperations.live().remove(provider, profile: name)
        case .cooldown(let row):
          _ = try profiles().cooldown(
            provider: row.provider, profile: row.profile, duration: Double(request.minutes) * 60)
        case .clearCooldown(let row):
          try profiles().clearCooldown(provider: row.provider, profile: row.profile)
        case .removeCLI(let row):
          try profiles().remove(provider: row.provider, profile: row.profile)
        }
      },
      inspect: { provider in
        try AppCredentialOperations.live().doctor(provider: provider).allSatisfy { $0.outcome != .fail }
      })
  }

  static func installedCLI(in folders: [String]) -> String? {
    for folder in folders where folder.hasPrefix("/") {
      let url = URL(fileURLWithPath: folder).appendingPathComponent("agents").resolvingSymlinksInPath()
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
      // Core addresses mutations by name. Reject a replaced registration or resolved recovery
      // before handing a confirmed action to the writer.
      let current = CredentialInventory(
        desktop: request.action.cliProfile == nil ? try desktop() : nil,
        cli: request.action.cliProfile != nil ? try cli() : nil, executable: nil)
      guard request.action.allowed(in: current) else { throw CredentialIssue.changed }
      try perform(request)
      issue = nil
    } catch let error as AppCredentialError {
      issue = .desktop(error)
    } catch let error as CredentialIssue {
      issue = error
    } catch CredentialError.profileBusy {
      issue = .busy
    } catch {
      issue = .unavailable
    }
    return CoreCompletion(
      disposition: issue == nil ? .completed : .failed, output: .credentials(inventory(), issue))
  }
}
