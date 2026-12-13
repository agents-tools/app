import AgentsCredentials
import Foundation
import Observation

enum CredentialIssue: Error, Equatable {
  case desktop(AppCredentialError)
  case busy, changed, unavailable, cancelled

  var title: String {
    switch self {
    case .desktop(.conflict): "Desktop account changed"
    case .desktop(.rolledBack): "Previous login restored"
    case .desktop(.recoveryRequired), .desktop(.pending): "Rollback required"
    case .desktop(.appliedRelaunchFailed): "Login changed • Reopen the app"
    case .desktop(.cleanupFailed): "Account records updated • Cleanup incomplete"
    case .desktop(.uncertainPersistence): "Check account status"
    case .desktop(.interaction): "Keychain access denied"
    case .changed: "Account status changed"
    case .busy: "CLI profile in use"
    case .cancelled: "Cancelled before starting"
    default: "Couldn’t complete the account change"
    }
  }

  var message: String {
    switch self {
    case .desktop(.conflict):
      "The login, saved profile or recovery status changed. The current login was left in place. Review the updated accounts before continuing."
    case .desktop(.rolledBack):
      "The switch didn’t complete. The previous login was restored and verified."
    case .desktop(.recoveryRequired), .desktop(.pending):
      "Roll back the interrupted switch for the marked provider before changing desktop accounts."
    case .desktop(.appliedRelaunchFailed):
      "The new login was committed. Reopen the desktop app manually to use it."
    case .desktop(.cleanupFailed):
      "The account index was updated. A retired Keychain item remains. Check account status before taking further action."
    case .desktop(.uncertainPersistence):
      "The account index may not have been saved. Choose Check Status to inspect the records and recovery state before another desktop change."
    case .desktop(.duplicate): "That name is already saved. Choose another profile name."
    case .desktop(.running):
      "Quit the desktop app or allow it to reload when you confirm the change."
    case .desktop(let error): error.rawValue
    case .changed: "Review the updated list before confirming a new action."
    case .busy: "Close the session that’s using this profile before removing it."
    case .cancelled: "No changes were made."
    case .unavailable: "Check account permissions and run agents credentials doctor in Terminal."
    }
  }
}

@MainActor @Observable
final class CredentialsModel {
  let client: CredentialClient?
  private(set) var inventory: CredentialInventory?
  private(set) var inspectionRequired: ProviderID?
  private(set) var inspectionFailed = false
  private(set) var issue: CredentialIssue?
  private(set) var lastAction: CredentialAction?
  private(set) var busy = false

  init(client: CredentialClient?) { self.client = client }

  func allows(_ action: CredentialAction) -> Bool {
    guard !busy, let inventory, action.allowed(in: inventory) else { return false }
    if action.cliProfile != nil { return true }
    if inspectionRequired != nil { return false }
    if case .desktop(.recoveryRequired) = issue, inventory.pending == nil { return false }
    return true
  }

  func begin(_ action: CredentialAction? = nil) {
    busy = true
    if let action {
      lastAction = action
      issue = nil
    }
  }

  func finish(_ result: CoreCompletion, action: CredentialAction?, inspecting: Bool) {
    busy = false
    guard case .credentials(let updated, let problem) = result.output else {
      if action != nil { issue = .cancelled }
      return
    }
    inventory = updated
    if let action {
      issue = problem
      if problem == .desktop(.uncertainPersistence) {
        inspectionRequired = action.provider
        inspectionFailed = false
      }
    } else if inspecting, let desktop = updated.desktop,
      result.disposition == .completed || desktop.contains(where: \.pending)
    {
      inspectionRequired = nil
      inspectionFailed = false
      issue = updated.pending == nil ? nil : .desktop(.pending)
      lastAction = nil
    } else if inspecting {
      inspectionFailed = true
    } else if !inspecting, issue == .desktop(.recoveryRequired), updated.pending == nil,
      updated.desktop != nil
    {
      issue = nil
      lastAction = nil
    }
  }
}

extension AppModel {
  func readCredentials(checkStatus: Bool = false) {
    guard let client = credentials.client, !credentials.busy, !isTerminating else { return }
    let provider = checkStatus ? credentials.inspectionRequired : nil
    credentials.begin()
    startOperation(
      title: "Read credentials", scope: .init(kind: .user, root: home),
      purpose: .credentialsRead(inspecting: provider != nil)
    ) {
      let passed = provider.map { (try? client.inspect($0)) == true } ?? true
      return CoreCompletion(
        disposition: passed ? .completed : .failed, output: .credentials(client.inventory(), nil))
    }
  }

  func canPerform(_ action: CredentialAction) -> Bool {
    !isApplying && !isTerminating && credentials.allows(action)
  }

  func confirmCredential(_ request: CredentialRequest) {
    guard let client = credentials.client, canPerform(request.action) else { return }
    if case .save = request.action, !ProviderID.isValidProfileName(request.name) { return }
    credentials.begin(request.action)
    startOperation(
      title: request.action.title, scope: .init(kind: .user, root: home),
      purpose: .credentialChange(request.action)
    ) { client.execute(request) }
  }
}
