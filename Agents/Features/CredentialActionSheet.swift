import AgentsCredentials
import SwiftUI

extension CredentialAction {
  var title: String {
    switch self {
    case .save: "Save Current"
    case .use: "Switch"
    case .rollback: "Roll Back"
    case .restore: "Restore"
    case .removeDesktop, .removeCLI: "Remove"
    case .cooldown: "Set Cooldown"
    case .clearCooldown: "Clear Cooldown"
    }
  }

  var changesLogin: Bool {
    switch self {
    case .use, .rollback, .restore: true
    default: false
    }
  }

  var detail: String {
    switch self {
    case .save:
      "Save the current Mac login to Keychain under a new profile name."
    case .use(_, _, let name):
      "Switch the active Mac login to “\(name)”."
    case .rollback(_, let recovery):
      recovery
        ? "Recover the login from the interrupted switch. Leave the desktop app closed until recovery finishes."
        : "Return to the login saved before the last switch. This can sign you out if there was no login."
    case .restore:
      "Return to the original login saved before the first switch. This can sign you out if there was no login."
    case .removeDesktop(_, _, let name):
      "Delete the saved desktop login “\(name)” from Keychain. The active login and CLI profiles stay in place."
    case .removeCLI(let row):
      "Permanently delete the CLI profile “\(row.profile)” and its local files, including sessions. Saved desktop logins stay in place."
    case .cooldown(let row):
      "Skip “\(row.profile)” during automatic CLI profile selection. You can still select it by name."
    case .clearCooldown(let row):
      "Allow automatic selection of “\(row.profile)” when it’s available."
    }
  }
}

struct CredentialActionSheet: View {
  let model: AppModel
  @State var request: CredentialRequest
  @State private var submitted = false
  @Environment(\.dismiss) private var dismiss

  private var action: CredentialAction { request.action }
  private var valid: Bool {
    if case .save = action { return ProviderID.isValidProfileName(request.name) }
    return true
  }
  private var destructive: Bool {
    switch action {
    case .removeCLI, .removeDesktop: true
    default: false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(action.provider.displayName, systemImage: action.cliProfile == nil ? "desktopcomputer" : "terminal")
        .font(.headline)
      if submitted {
        if model.credentials.busy {
          ProgressView("Updating account…").controlSize(.small)
        } else {
          if let issue = model.credentials.issue {
            Text(issue.title).font(.headline)
            Text(issue.message)
          } else {
            Label("Account updated", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
          }
          HStack {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
          }
        }
      } else {
        Text(action.detail)
        if case .save = action {
          TextField("Profile name", text: $request.name, prompt: Text("work"))
            .autocorrectionDisabled()
          Text("Use 1–64 lowercase letters, digits or hyphens. Start with a letter or digit. The names auto, default, all and help are reserved.")
            .font(.callout).foregroundStyle(.secondary)
        }
        if case .cooldown = action {
          Picker("Duration", selection: $request.minutes) {
            ForEach([15, 30, 60, 120, 240], id: \.self) { Text("\($0) minutes").tag($0) }
          }
        }
        if action.changesLogin {
          Text("This also affects the default CLI login. Close independent CLI sessions first.")
          if action.provider == .claude {
            Text("Claude Desktop session switching is unverified.").foregroundStyle(.secondary)
          }
          Toggle("Quit and reopen the desktop app if running", isOn: $request.reload)
        }
        HStack {
          Spacer()
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
          Button(action.title, role: destructive ? .destructive : nil) {
            model.confirmCredential(request)
            submitted = model.credentials.busy
          }
          .disabled(!valid || !model.canPerform(action))
          .keyboardShortcut(destructive ? nil : .defaultAction)
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(24)
    .frame(width: 440)
    .interactiveDismissDisabled(submitted && model.credentials.busy)
  }
}
