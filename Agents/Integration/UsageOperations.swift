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
  var refresh: @Sendable (ProviderID, String, UUID) throws -> Void
  var local: @Sendable (ProviderID, String) throws -> [ProfileUsageReport]

  static func live(environment: [String: String]) -> Self {
    @Sendable func operations() throws -> UsageOperations {
      try UsageOperations(
        credentials: CredentialOperations(
          paths: CredentialPaths(environment: environment), environment: environment))
    }
    return Self(
      cached: { try operations().cachedReport(domain: $0) },
      refresh: { provider, profile, registrationID in
        try operations().refresh(
          provider: provider, profile: profile, domain: .cli, expectedRegistrationID: registrationID
        )
      },
      local: { try operations().report(provider: $0, profile: $1, domain: .cli) })
  }

  private func failureMessage(_ error: Error) -> String {
    switch error {
    case let issue as UsageError: issue.rawValue
    case CredentialError.profileBusy: "The CLI profile is busy."
    case CredentialError.nativeExecutableUnavailable:
      "The provider command isn’t available to this app."
    default: "Couldn’t update usage. Check the CLI profile in Terminal."
    }
  }

  func read(refreshing target: ProfileUsageReport? = nil) -> CoreCompletion {
    let desktop = try? cached(.app)
    var cli = try? cached(.cli)
    var message: String?
    if let target {
      var detail: String?
      do {
        guard target.domain == .cli,
          let row = cli?.first(where: { $0.matches(target) })
        else { throw UsageError.registrationChanged }
        if row.capabilities.officialRefresh {
          do {
            try refresh(row.provider, row.profile, target.registrationID)
            cli = try cached(.cli)
          } catch UsageError.registrationChanged, CredentialError.registrationChanged {
            throw UsageError.registrationChanged
          } catch {
            detail = failureMessage(error)
          }
        }
        guard let current = cli?.firstIndex(where: { $0.matches(target) }) else {
          throw UsageError.registrationChanged
        }
        if row.capabilities.localSessions {
          let reports = try local(row.provider, row.profile)
          guard let report = reports.first(where: { $0.matches(target) }) else {
            throw UsageError.registrationChanged
          }
          cli?[current] = report
        }
      } catch UsageError.registrationChanged, CredentialError.registrationChanged {
        cli = try? cached(.cli)
        detail = "The CLI profile changed. Review the current profile before refreshing."
      } catch {
        detail = detail ?? failureMessage(error)
      }
      if let detail {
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
