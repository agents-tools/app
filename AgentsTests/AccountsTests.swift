import AgentsCredentials
import AgentsUsage
import Foundation
import Synchronization
import Testing

@testable import AgentsApp

private final class AccountFixture: Sendable {
  struct State {
    var calls: [String] = []
    var desktop = true
    var cli = true
    var pending = false
    var failure: AppCredentialError?
    var unreadableUsage: CredentialDomain?
    var inspectionPasses = true
  }

  let state = Mutex(State())
  let desktopID = UUID()
  let cliID = UUID()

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
                ? [.init(id: desktopID, name: "work", active: false, available: true)] : []),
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
      perform: { [self] request in
        record(request.action.title)
        try state.withLock { value in
          if let failure = value.failure {
            if failure == .recoveryRequired { value.pending = true }
            throw failure
          }
          switch request.action {
          case .removeCLI: value.cli = false
          case .removeDesktop: value.desktop = false
          case .rollback: value.pending = false
          default: break
          }
        }
      },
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
      refresh: { [self] provider, name in record("refresh \(provider.rawValue) \(name)") },
      local: { [self] _, _ in
        record("local")
        return [try report(.cli, total: 250)]
      })
  }

  @MainActor func model(home: URL, credentials: CredentialClient? = nil, usage: UsageClient? = nil)
    -> AppModel
  {
    AppModel(
      home: home, preferences: AppPreferences(defaults: nil), processEnvironment: ["HOME": home.path],
      credentialClient: credentials ?? self.credentials, usageClient: usage ?? self.usage)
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
    let action: CredentialAction = domain == .app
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
    usage.refresh = { _, _ in throw SensitiveFixtureError() }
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
    #expect(CredentialClient.installedCLI(in: [fixture.home.path]) == cli.resolvingSymlinksInPath().path)
  }

  @Test func staleRemovalAndRefreshCannotTargetAReplacementProfile() async throws {
    let fixture = try TestFixture()
    defer { try? fixture.remove() }
    let spy = AccountFixture()
    let replacement = AccountFixture()
    var usage = spy.usage
    usage.cached = { domain in
      if spy.state.withLock({ $0.cli }) { return try spy.usage.cached(domain) }
      return try replacement.usage.cached(domain)
    }
    var credentials = spy.credentials
    credentials.cli = {
      if spy.state.withLock({ $0.cli }) { return try spy.credentials.cli() }
      return try replacement.credentials.cli()
    }
    let model = spy.model(home: fixture.home, credentials: credentials, usage: usage)
    model.readCredentials()
    model.readUsage()
    try await idle(model)
    let profile = try #require(model.credentials.inventory?.cli?.first)
    let row = try #require(model.usage.result?.cli?.first)
    spy.state.withLock { $0.cli = false }
    model.confirmCredential(.init(action: .removeCLI(profile)))
    try await idle(model)
    #expect(model.credentials.issue == .changed)
    #expect(!spy.calls.contains("Remove"))
    model.readUsage(refreshing: row)
    try await idle(model)
    #expect(model.usage.result?.message != nil)
    #expect(!spy.calls.contains("refresh codex work"))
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
