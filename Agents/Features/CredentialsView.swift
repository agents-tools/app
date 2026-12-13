import AgentsCredentials
import SwiftUI

struct AccountBadge: View {
  let text: String
  var color: Color = .secondary

  var body: some View {
    Text(text).font(.caption.weight(.medium))
      .foregroundStyle(color)
      .padding(.horizontal, 7).padding(.vertical, 3)
      .background(color.opacity(0.12), in: Capsule())
      .fixedSize()
  }
}

struct CredentialsView: View {
  let model: AppModel
  @State private var confirmation: CredentialRequest?
  private var state: CredentialsModel { model.credentials }

  var body: some View {
    Form {
      if let inventory = state.inventory {
        if let provider = state.inspectionRequired {
          Section("Check \(provider.displayName) Account Records") {
            if state.inspectionFailed {
              Text("The account checks didn’t pass. Run agents credentials doctor in Terminal for details.")
            } else {
              Text("The last change may not have been saved. Check status before changing desktop logins.")
            }
            Button("Check Status") { model.readCredentials(checkStatus: true) }
              .disabled(state.busy || model.isTerminating)
          }
        } else if let issue = state.issue, let action = state.lastAction {
          Section(action.provider.displayName) {
            Label(issue.title, systemImage: "exclamationmark.triangle")
            Text(issue.message).foregroundStyle(.secondary)
          }
        }
        desktop(inventory)
        cli(inventory)
      } else if state.client == nil {
        Text("Live accounts are unavailable in this fixture.")
      } else {
        ProgressView("Reading accounts…")
      }
    }
    .formStyle(.grouped)
    .onAppear { model.readCredentials() }
    .sheet(item: $confirmation) { request in
      CredentialActionSheet(model: model, request: request)
    }
  }

  private func desktop(_ inventory: CredentialInventory) -> some View {
    Section {
      if let providers = inventory.desktop {
        ForEach(providers) { provider in
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Label(provider.id.displayName, systemImage: "desktopcomputer")
                .fontWeight(.medium)
              if provider.pending { AccountBadge(text: "Recovery required", color: .orange) }
              Spacer()
              if provider.pending {
                actionButton(.rollback(provider.id, recovery: true))
              } else {
                actionButton(.save(provider.id))
                Menu {
                  actionButton(.rollback(provider.id, recovery: false))
                  actionButton(.restore(provider.id))
                } label: {
                  Label("Recovery Options", systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
              }
            }
            ForEach(provider.profiles) { profile in
              HStack {
                Text(profile.name).textSelection(.enabled)
                if profile.active { AccountBadge(text: "Active", color: .green) }
                if !profile.available { AccountBadge(text: "Unavailable", color: .orange) }
                Spacer()
                actionButton(.use(provider.id, profile.id, profile.name))
                actionButton(.removeDesktop(provider.id, profile.id, profile.name))
              }
              .padding(.leading, 24)
            }
          }
        }
      } else {
        Label("Desktop account records are unavailable.", systemImage: "exclamationmark.triangle")
      }
    } header: {
      Text("Desktop App Accounts")
    } footer: {
      Text("Switching the active login on this Mac also changes the default CLI login. Claude Code uses this login. Claude Desktop session switching is unverified.")
    }
  }

  private func cli(_ inventory: CredentialInventory) -> some View {
    Section {
      if let profiles = inventory.cli {
        if profiles.isEmpty { Text("No CLI profiles saved.").foregroundStyle(.secondary) }
        ForEach(profiles, id: \.registrationID) { row in
          HStack {
            Label {
              VStack(alignment: .leading) {
                Text(row.profile)
                Text(row.provider.displayName).font(.caption).foregroundStyle(.secondary)
                if row.remainingCooldownSeconds > 0, let until = row.cooldownUntil {
                  Text("Until \(until.formatted())").font(.caption).foregroundStyle(.secondary)
                }
              }
            } icon: { Image(systemName: "terminal") }
            if row.available { AccountBadge(text: "Available", color: .green) }
            if row.activeLease { AccountBadge(text: "Busy", color: .orange) }
            if row.remainingCooldownSeconds > 0 { AccountBadge(text: "Cooling", color: .blue) }
            if !row.ready { AccountBadge(text: "Unavailable") }
            Spacer()
            actionButton(row.remainingCooldownSeconds > 0 ? .clearCooldown(row) : .cooldown(row))
            actionButton(.removeCLI(row))
          }
        }
      } else {
        Label("CLI profiles are unavailable.", systemImage: "exclamationmark.triangle")
      }
      LabeledContent("Agents CLI") {
        if let path = inventory.executable {
          Text(path).textSelection(.enabled)
          AccountBadge(text: "Detected", color: .green)
        } else {
          AccountBadge(text: "Not found", color: .orange)
        }
      }
      DisclosureGroup("Use CLI Profiles in Terminal") {
        Text("Run these commands in Terminal with the agents CLI installed. Replace codex and work with your provider and profile.")
        Text("agents credentials cli login codex work\nagents credentials cli exec codex work -- codex\nagents credentials cli shim sync")
          .font(.system(.body, design: .monospaced)).textSelection(.enabled)
      }
    } header: {
      Text("CLI Accounts")
    } footer: {
      Text("CLI profiles keep their own logins and sessions. Use the CLI to sign in, run a command or update shims.")
    }
  }

  private func actionButton(_ action: CredentialAction) -> some View {
    Button(action.title + "…") { confirmation = CredentialRequest(action: action) }
      .disabled(!model.canPerform(action))
  }
}
