import AgentsUsage
import Foundation
import Observation

@MainActor @Observable
final class UsageModel {
  let client: UsageClient?
  private(set) var result: UsageResult?
  private(set) var busy = false
  private(set) var refreshing: UUID?

  init(client: UsageClient?) { self.client = client }

  func begin(_ target: ProfileUsageReport?) {
    busy = true
    refreshing = target?.registrationID
  }

  func finish(_ completion: CoreCompletion) {
    busy = false
    refreshing = nil
    if case .usage(let report) = completion.output { result = report }
  }
}

extension AppModel {
  func readUsage(refreshing target: ProfileUsageReport? = nil) {
    guard !isTerminating, !usage.busy, let client = usage.client else { return }
    if let target {
      guard !isApplying, target.domain == .cli,
        target.capabilities.officialRefresh || target.capabilities.localSessions,
        usage.result?.cli?.contains(where: { $0.matches(target) }) == true
      else { return }
    }
    usage.begin(target)
    startOperation(
      title: target == nil ? "Read cached usage" : "Refresh CLI usage",
      scope: .init(kind: .user, root: home), purpose: target == nil ? .usageRead : .usageRefresh
    ) { client.read(refreshing: target) }
  }
}
