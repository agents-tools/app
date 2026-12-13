import AgentsCredentials
import AgentsUsage
import Foundation

struct UsageResult: Sendable {
  let desktop: [ProfileUsageReport]?
  let cli: [ProfileUsageReport]?
  let message: String?
}

struct UsageClient: Sendable {
  var cached: @Sendable (CredentialDomain) throws -> [ProfileUsageReport]
  var refresh: @Sendable (ProviderID, String) throws -> Void
  var local: @Sendable (ProviderID, String) throws -> [ProfileUsageReport]

  static func live(environment: [String: String]) -> Self {
    @Sendable func operations() throws -> UsageOperations {
      try UsageOperations(
        credentials: CredentialOperations(
          paths: CredentialPaths(environment: environment), environment: environment))
    }
    return Self(
      cached: { try operations().cachedReport(domain: $0) },
      refresh: { try operations().refresh(provider: $0, profile: $1, domain: .cli) },
      local: { try operations().report(provider: $0, profile: $1, domain: .cli) })
  }

  func read(refreshing target: ProfileUsageReport? = nil) -> CoreCompletion {
    let desktop = try? cached(.app)
    var cli = try? cached(.cli)
    var message: String?
    if let target {
      do {
        guard target.domain == .cli,
          let index = cli?.firstIndex(where: { $0.matches(target) }), let row = cli?[index]
        else { throw UsageError.registrationChanged }
        if row.capabilities.officialRefresh {
          try refresh(row.provider, row.profile)
          cli = try cached(.cli)
        }
        if row.capabilities.localSessions {
          let reports = try local(row.provider, row.profile)
          guard let report = reports.first(where: { $0.matches(target) }),
            let current = cli?.firstIndex(where: { $0.matches(target) })
          else { throw UsageError.registrationChanged }
          cli?[current] = report
        }
      } catch {
        let detail = switch error {
        case let issue as UsageError: issue.rawValue
        case CredentialError.profileBusy: "The CLI profile is busy."
        case CredentialError.nativeExecutableUnavailable: "The provider command isn’t available to this app."
        default: "Couldn’t update usage. Check the CLI profile in Terminal."
        }
        message = "\(target.provider.displayName) · \(target.profile) — \(detail)"
      }
    }
    let result = UsageResult(desktop: desktop, cli: cli, message: message)
    return CoreCompletion(
      disposition: message == nil ? .completed : .failed, output: .usage(result))
  }
}

extension ProfileUsageReport {
  func matches(_ other: Self) -> Bool {
    domain == other.domain && registrationID == other.registrationID
      && provider == other.provider && profile == other.profile
  }
}
