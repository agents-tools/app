import AgentsCredentials
import AgentsUsage
import Foundation
import Synchronization
import Testing

@testable import AgentsApp

private final class AccountFixture: Sendable {
  struct State {
    var calls: [String] = []
    var desktopID = UUID()
    var cliID = UUID()
    var writes: [String] = []
    var desktop = true
    var cli = true
    var pending = false
    var failure: AppCredentialError?
    var unreadableUsage: CredentialDomain?
    var inspectionPasses = true
  }

  let state = Mutex(State())
  var desktopID: UUID { state.withLock { $0.desktopID } }
  var cliID: UUID { state.withLock { $0.cliID } }

  var calls: [String] { state.withLock { $0.calls } }

  func record(_ call: String) {
    #expect(!Thread.isMainThread)
    state.withLock { $0.calls.append(call) }
  }

  var credentials: CredentialClient {
    CredentialClient(
      desktop: { [self] in
        record("desktop status")
        return state.withLock { value in
          [
            DesktopProvider(
              id: .codex, pending: value.pending,
              profiles: value.desktop
                ? [.init(id: value.desktopID, name: "work", active: false, available: true)] : []),
            DesktopProvider(id: .claude, pending: false, profiles: []),
          ]
        }
      },
      cli: { [self] in
        record("cli list")
        guard state.withLock({ $0.cli }) else { return [] }
        let json = """
          {"provider":"codex","profile":"work","registrationID":"\(cliID)",
           "ready":true,"activeLease":false,"remainingCooldownSeconds":0,"available":true}
          """
        return [try JSONDecoder().decode(ProfileSnapshot.self, from: Data(json.utf8))]
      },
      executable: { nil },
      perform: { [self] in try $0.perform(desktop: { self }, cli: { self }) },
      inspect: { [self] _ in
        record("inspect")
        return state.withLock { $0.inspectionPasses }
      })
  }

  func report(_ domain: CredentialDomain, total: Int) throws -> ProfileUsageReport {
    let cli = domain == .cli
    let json = """
      {"domain":"\(domain.rawValue)","registrationID":"\(cli ? cliID : desktopID)",
       "provider":"codex","profile":"work",
       "capabilities":{"localSessions":\(cli),"statusLineIngest":false,"officialRefresh":\(cli)},
       "localUsage":{"totalTokens":\(total),"source":"codexSession","measurement":"localCount"},
       "quota":[{"bucketID":"primary","label":"Primary","remainingPercent":42,
       "freshness":"stale","source":"codexAppServer","measurement":"serverSnapshot"}]}
      """
    return try JSONDecoder().decode(ProfileUsageReport.self, from: Data(json.utf8))
  }

  var usage: UsageClient {
    UsageClient(
      cached: { [self] domain in
        record("cached " + domain.rawValue)
        if state.withLock({ $0.unreadableUsage == domain }) { throw UsageError.invalid }
        return [try report(domain, total: domain == .app ? 42 : 100)]
      },
      refresh: { [self] provider, name, id in
        try state.withLock { value in
          guard id == value.cliID else { throw UsageError.registrationChanged }
          value.calls.append("refresh \(provider.rawValue) \(name)")
        }
      },
      local: { [self] _, _ in
        record("local")
        return [try report(.cli, total: 250)]
      })
  }

  @MainActor func model(home: URL, credentials: CredentialClient? = nil, usage: UsageClient? = nil)
    -> AppModel
  {
    AppModel(
      home: home, preferences: AppPreferences(defaults: nil),
      processEnvironment: ["HOME": home.path],
      credentialClient: credentials ?? self.credentials, usageClient: usage ?? self.usage)
  }
}

extension AccountFixture: DesktopCredentialWriter, CLICredentialWriter {
  private func write(
    _ operation: String, domain: CredentialDomain, expected: UUID?,
    rollbackMode: AppRollbackMode = .any,
    update: (inout State) -> Void = { _ in }
  ) throws {
    record(operation)
    try state.withLock { value in
      if let expected, domain == .cli, expected != value.cliID {
        throw CredentialError.registrationChanged(provider: .codex, profile: "work")
      }
      if let expected, domain == .app, expected != value.desktopID {
        throw AppCredentialError.conflict
      }
      switch rollbackMode {
      case .any: break
      case .recoveryOnly:
        guard value.pending else { throw AppCredentialError.conflict }
      case .ordinaryOnly:
        guard !value.pending else { throw AppCredentialError.conflict }
      }
      if let failure = value.failure {
        if failure == .recoveryRequired { value.pending = true }
        throw failure
      }
      value.writes.append(operation)
      update(&value)
    }
  }

  func save(_ provider: ProviderID, profile: String, force: Bool, hint: String?) throws {
    try write("Save Current", domain: .app, expected: nil)
  }

  func change(
    _ provider: ProviderID, _ change: AppChange, reload: Bool,
    expectedRegistrationID: UUID?, rollbackMode: AppRollbackMode
  ) throws {
    switch change {
    case .use:
      #expect(rollbackMode == .any)
      try write("Switch", domain: .app, expected: expectedRegistrationID)
    case .rollback:
      try write(
        "Roll Back", domain: .app, expected: expectedRegistrationID, rollbackMode: rollbackMode
      ) {
        $0.pending = false
      }
    case .restore:
      #expect(rollbackMode == .any)
      try write("Restore", domain: .app, expected: nil)
    }
  }

  func remove(_ provider: ProviderID, profile: String, expectedRegistrationID: UUID?) throws {
    try write("Remove desktop", domain: .app, expected: expectedRegistrationID) {
      $0.desktop = false
    }
  }

  func remove(provider: ProviderID, profile: String, expectedRegistrationID: UUID?) throws {
    try write("Remove CLI", domain: .cli, expected: expectedRegistrationID) { $0.cli = false }
  }

  func cooldown(
    provider: ProviderID, profile: String, duration: TimeInterval, reason: String?,
    expectedRegistrationID: UUID?
  ) throws -> Date {
    try write("Cooldown", domain: .cli, expected: expectedRegistrationID)
    return Date(timeIntervalSince1970: duration)
  }

  func clearCooldown(provider: ProviderID, profile: String, expectedRegistrationID: UUID?) throws {
    try write("Clear cooldown", domain: .cli, expected: expectedRegistrationID)
  }
}

private struct SensitiveFixtureError: LocalizedError {
  let errorDescription: String? = "fixture-secret-token-9d6747"
}

@Suite("Accounts", .timeLimit(.minutes(1)))
@MainActor
struct AccountsTests {
  private func idle(_ model: AppModel) async throws {
    for _ in 0..<2000 {
      if model.operations.isEmpty { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw CancellationError()
  }

  @Test(arguments: [false, true])
  func browsingAndModificationAreIndependentOfProject(invalid: Bool) async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    if invalid { try fixture.writeManifest("version: [") }
    let before = try fixture.entries()
    let spy = AccountFixture()
    let model = spy.model(home: fixture.home)
    model.select(.init(kind: .project, root: fixture.project))
    try await idle(model)
    if invalid { #expect(!model.canModify) }
    for page in [WorkspacePage.credentials, .usage] {
      model.page = page
      #expect(page.isScopeIndependent && !page.showsClientFilter && !page.hasInspector)
      model.refreshPage()
      try await idle(model)
    }
    #expect(spy.calls == ["desktop status", "cli list", "cached app", "cached cli"])
    #expect(try fixture.entries() == before)
    #expect(model.canPerform(.save(.codex)))
    model.confirmCredential(.init(action: .save(.codex), name: "work-2"))
    try await idle(model)
    #expect(spy.calls.contains("Save Current"))
  }

  @Test(arguments: [
    AppCredentialError.conflict, .rolledBack, .recoveryRequired, .appliedRelaunchFailed,
    .cleanupFailed, .uncertainPersistence, .interaction, .busy, .timeout, .running,
  ])
  func desktopFailuresPreserveTheirOutcome(_ failure: AppCredentialError) async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    spy.state.withLock { $0.failure = failure }
    let model = spy.model(home: fixture.home)
    model.readCredentials()
    try await idle(model)
    let action = CredentialAction.use(.codex, spy.desktopID, "work")
    model.confirmCredential(.init(action: action, reload: true))
    try await idle(model)
    let issue = try #require(model.credentials.issue)
    #expect(issue == .desktop(failure))
    #expect(model.diagnostics.isEmpty)
    switch failure {
    case .conflict: #expect(issue.message.contains("left in place"))
    case .rolledBack: #expect(issue.message.contains("restored and verified"))
    case .appliedRelaunchFailed: #expect(issue.message.contains("committed"))
    case .cleanupFailed: #expect(issue.message.contains("index was updated"))
    case .recoveryRequired:
      #expect(!model.canPerform(action))
      #expect(!model.canPerform(.save(.claude)))
      #expect(!model.canPerform(.rollback(.claude, recovery: true)))
      let rollback = CredentialAction.rollback(.codex, recovery: true)
      #expect(model.canPerform(rollback))
      spy.state.withLock { $0.failure = nil }
      model.confirmCredential(.init(action: rollback))
      try await idle(model)
      #expect(model.canPerform(action))
    case .uncertainPersistence:
      #expect(!model.canPerform(action))
      model.readCredentials()
      try await idle(model)
      #expect(!model.canPerform(action))
      spy.state.withLock { $0.inspectionPasses = false }
      model.readCredentials(checkStatus: true)
      try await idle(model)
      #expect(!model.canPerform(action))
      #expect(model.credentials.inspectionFailed)
      spy.state.withLock { $0.inspectionPasses = true }
      model.readCredentials(checkStatus: true)
      try await idle(model)
      #expect(model.canPerform(action))
    default: #expect(!issue.message.isEmpty)
    }
  }

  @Test(arguments: [CredentialDomain.app, .cli])
  func removalOnlyTouchesTheConfirmedDomain(domain: CredentialDomain) async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    let model = spy.model(home: fixture.home)
    model.readCredentials()
    try await idle(model)
    let row = try #require(model.credentials.inventory?.cli?.first)
    let action: CredentialAction =
      domain == .app
      ? .removeDesktop(.codex, spy.desktopID, "work") : .removeCLI(row)
    model.confirmCredential(.init(action: action))
    try await idle(model)
    let remaining = try #require(model.credentials.inventory)
    #expect(remaining.cli?.isEmpty == (domain == .cli))
    #expect(remaining.desktop?.first?.profiles.isEmpty == (domain == .app))
    #expect(!model.canPerform(action))
  }

  @Test func cachedUsageSeparatesRegistrationsAndRefreshOnlyRunsForCLI() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    let model = spy.model(home: fixture.home)
    model.readUsage()
    try await idle(model)
    let desktop = try #require(model.usage.result?.desktop?.first)
    let cli = try #require(model.usage.result?.cli?.first)
    #expect(desktop.profile == cli.profile && !desktop.matches(cli))
    #expect(desktop.localUsage?.totalTokens == 42)
    #expect(cli.localUsage?.totalTokens == 100)
    #expect(cli.quota.first?.freshness == .stale)
    model.readUsage(refreshing: desktop)
    #expect(spy.calls == ["cached app", "cached cli"])
    spy.state.withLock { $0.unreadableUsage = .app }
    model.readUsage(refreshing: cli)
    try await idle(model)
    #expect(model.usage.result?.desktop == nil)
    #expect(model.usage.result?.cli?.first?.localUsage?.totalTokens == 250)
    #expect(spy.calls.suffix(3) == ["refresh codex work", "cached cli", "local"])
  }

  @Test func unexpectedClientErrorsDoNotExposeTheirPayload() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    var credentials = spy.credentials
    credentials.perform = { _ in throw SensitiveFixtureError() }
    var usage = spy.usage
    usage.refresh = { _, _, _ in throw SensitiveFixtureError() }
    let model = spy.model(home: fixture.home, credentials: credentials, usage: usage)
    model.readCredentials()
    model.readUsage()
    try await idle(model)
    let row = try #require(model.usage.result?.cli?.first)
    model.confirmCredential(.init(action: .use(.codex, spy.desktopID, "work")))
    try await idle(model)
    model.readUsage(refreshing: row)
    try await idle(model)
    let issue = try #require(model.credentials.issue)
    let usageMessage = try #require(model.usage.result?.message)
    #expect(issue == .unavailable)
    for text in [issue.title, issue.message, usageMessage, String(describing: model.diagnostics)] {
      #expect(!text.contains("fixture-secret-token-9d6747"))
    }
  }

  @Test func executableDetectionRejectsGUIAndRequiresAnExecutableFile() throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let binary = fixture.home.appendingPathComponent("Agents App")
    let cli = fixture.home.appendingPathComponent("agents")
    try Data().write(to: binary)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    try FileManager.default.createSymbolicLink(at: cli, withDestinationURL: binary)
    #expect(CredentialClient.installedCLI(in: [fixture.home.path]) == nil)
    try FileManager.default.removeItem(at: cli)
    try Data().write(to: cli)
    #expect(CredentialClient.installedCLI(in: [fixture.home.path]) == nil)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    #expect(
      CredentialClient.installedCLI(in: [fixture.home.path]) == cli.resolvingSymlinksInPath().path)
  }

  @Test func replacementAtWriteRejectsEveryConfirmedProfileMutation() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    var credentials = spy.credentials
    let perform = credentials.perform
    credentials.perform = { request in
      // Another process re-registers the same name after confirmation, just before the lock.
      spy.state.withLock { value in
        if request.action.cliProfile == nil {
          value.desktopID = UUID()
        } else {
          value.cliID = UUID()
        }
      }
      try perform(request)
    }
    let model = spy.model(home: fixture.home, credentials: credentials)
    model.readCredentials()
    try await idle(model)
    let actions: [(String, (UUID, ProfileSnapshot) -> CredentialAction)] = [
      ("Switch", { id, _ in .use(.codex, id, "work") }),
      ("Remove desktop", { id, _ in .removeDesktop(.codex, id, "work") }),
      ("Remove CLI", { _, row in .removeCLI(row) }),
      ("Cooldown", { _, row in .cooldown(row) }),
      ("Clear cooldown", { _, row in .clearCooldown(row) }),
    ]
    for (operation, makeAction) in actions {
      let inventory = try #require(model.credentials.inventory)
      let desktop = try #require(inventory.desktop?.first?.profiles.first)
      let cli = try #require(inventory.cli?.first)
      let action = makeAction(desktop.id, cli)
      let expected: CredentialIssue = action.cliProfile == nil ? .desktop(.conflict) : .changed
      let before = spy.calls.count
      model.confirmCredential(.init(action: action))
      try await idle(model)
      #expect(spy.calls.dropFirst(before).first == operation)
      #expect(model.credentials.issue == expected)
      #expect(spy.state.withLock { $0.writes.isEmpty })
      #expect(model.credentials.inventory?.desktop?.first?.profiles.first?.id == spy.desktopID)
      #expect(model.credentials.inventory?.cli?.first?.registrationID == spy.cliID)
      #expect(!model.canPerform(action))
    }
  }

  @Test func completedRecoveryCannotFallThroughToOrdinaryRollback() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    spy.state.withLock { $0.pending = true }
    var credentials = spy.credentials
    let perform = credentials.perform
    credentials.perform = { request in
      spy.state.withLock { $0.pending = false }
      try perform(request)
    }
    let model = spy.model(home: fixture.home, credentials: credentials)
    model.readCredentials()
    try await idle(model)
    let recovery = CredentialAction.rollback(.codex, recovery: true)
    #expect(model.canPerform(recovery))
    model.confirmCredential(.init(action: recovery))
    try await idle(model)
    #expect(spy.calls.contains("Roll Back"))
    #expect(model.credentials.issue == .desktop(.conflict))
    #expect(spy.state.withLock { $0.writes.isEmpty })
    #expect(!model.canPerform(recovery))
    model.confirmCredential(.init(action: .rollback(.codex, recovery: false)))
    try await idle(model)
    #expect(spy.state.withLock { $0.writes } == ["Roll Back"])
  }

  @Test func ordinaryRollbackCannotRecoverANewlyInterruptedSwitch() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    var credentials = spy.credentials
    let perform = credentials.perform
    credentials.perform = { request in
      // Another process leaves a pending switch after confirmation but before the writer locks.
      if request.action == .rollback(.codex, recovery: false) {
        spy.state.withLock { $0.pending = true }
      }
      try perform(request)
    }
    let model = spy.model(home: fixture.home, credentials: credentials)
    model.readCredentials()
    try await idle(model)
    let ordinary = CredentialAction.rollback(.codex, recovery: false)
    let recovery = CredentialAction.rollback(.codex, recovery: true)
    #expect(model.canPerform(ordinary))
    model.confirmCredential(.init(action: ordinary))
    try await idle(model)
    #expect(spy.calls.contains("Roll Back"))
    #expect(model.credentials.issue == .desktop(.conflict))
    #expect(spy.state.withLock { $0.writes.isEmpty })
    #expect(model.credentials.inventory?.pending == .codex)
    #expect(!model.canPerform(ordinary))
    #expect(model.canPerform(recovery))

    model.confirmCredential(.init(action: recovery))
    try await idle(model)
    #expect(model.credentials.issue == nil)
    #expect(spy.state.withLock { $0.writes } == ["Roll Back"])
    #expect(model.credentials.inventory?.pending == nil)
    #expect(model.canPerform(ordinary))
  }

  @Test func replacementAtRefreshPreventsProviderLaunchAndLocalScan() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    var usage = spy.usage
    let refresh = usage.refresh
    usage.refresh = { provider, profile, id in
      spy.state.withLock { $0.cliID = UUID() }
      try refresh(provider, profile, id)
    }
    let model = spy.model(home: fixture.home, usage: usage)
    model.readUsage()
    try await idle(model)
    let row = try #require(model.usage.result?.cli?.first)
    model.readUsage(refreshing: row)
    try await idle(model)
    #expect(row.registrationID != spy.cliID)
    #expect(model.usage.result?.cli?.first?.registrationID == spy.cliID)
    #expect(model.usage.result?.message?.contains("profile changed") == true)
    #expect(!spy.calls.contains("refresh codex work"))
    #expect(!spy.calls.contains("local"))
  }

  @Test func codexQuotaFailureStillShowsLocalSessionUsage() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    var usage = spy.usage
    usage.refresh = { _, _, _ in throw UsageError.codexAuthenticationExpired }
    let model = spy.model(home: fixture.home, usage: usage)
    model.readUsage()
    try await idle(model)
    let row = try #require(model.usage.result?.cli?.first)
    #expect(row.localUsage?.totalTokens == 100)
    model.readUsage(refreshing: row)
    try await idle(model)
    let result = try #require(model.usage.result)
    #expect(result.cli?.first?.localUsage?.totalTokens == 250)
    #expect(result.message?.contains(UsageError.codexAuthenticationExpired.rawValue) == true)
    #expect(result.desktop?.first?.localUsage?.totalTokens == 42)
  }

  @Test func closingDuringSwitchWaitsForFinalOutcomeAcrossPages() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    let (events, signal) = AsyncStream.makeStream(of: String.self)
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    var client = spy.credentials
    client.perform = { request in
      #expect(!Thread.isMainThread)
      #expect(request.reload)
      signal.yield("running")
      gate.wait()
      throw AppCredentialError.appliedRelaunchFailed
    }
    let model = spy.model(home: fixture.home, credentials: client)
    model.page = .credentials
    model.readCredentials()
    try await idle(model)
    model.terminationReply = { signal.yield($0 ? "quit" : "cancel") }
    model.confirmCredential(.init(action: .use(.codex, spy.desktopID, "work"), reload: true))
    var iterator = events.makeAsyncIterator()
    #expect(await iterator.next() == "running")
    model.page = .usage
    #expect(model.isApplying)
    #expect(!model.canPerform(.save(.claude)))
    model.readUsage()
    #expect(model.requestTermination() == .later)
    #expect(model.credentials.busy)
    gate.signal()
    #expect(await iterator.next() == "quit")
    #expect(model.operations.isEmpty)
    #expect(!model.usage.busy)
    #expect(!spy.calls.contains("cached app"))
    #expect(model.credentials.issue == .desktop(.appliedRelaunchFailed))
  }
}
