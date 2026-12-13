import AgentsCredentials
import AgentsUsage
import SwiftUI

struct UsageView: View {
  let model: AppModel

  var body: some View {
    Form {
      if let result = model.usage.result {
        if let message = result.message {
          Label(message, systemImage: "exclamationmark.triangle")
        }
        observations("Desktop App", rows: result.desktop, footer: "Saved observations for desktop logins.")
        observations(
          "CLI", rows: result.cli,
          footer: "Refresh checks local sessions where available. For Codex and Antigravity it also runs the provider command, which may contact the service.")
      } else if model.usage.client == nil {
        Text("Live usage is unavailable in this fixture.")
      } else {
        ProgressView("Reading cached usage…")
      }
    }
    .formStyle(.grouped)
    .onAppear { model.readUsage() }
  }

  private func observations(_ title: String, rows: [ProfileUsageReport]?, footer: String) -> some View {
    Section {
      if let rows {
        if rows.isEmpty { Text("No accounts saved.").foregroundStyle(.secondary) }
        ForEach(rows, id: \.registrationID) { row in
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Label(row.profile, systemImage: row.domain == .app ? "desktopcomputer" : "terminal")
                .fontWeight(.medium)
              Text(row.provider.displayName).foregroundStyle(.secondary)
              if let tier = row.planTier { AccountBadge(text: tier) }
              Spacer()
              if row.domain == .cli && (row.capabilities.officialRefresh || row.capabilities.localSessions) {
                if model.usage.refreshing == row.registrationID {
                  ProgressView().controlSize(.small)
                } else {
                  Button("Refresh") { model.readUsage(refreshing: row) }
                    .disabled(model.usage.busy || model.isApplying || model.isTerminating)
                    .help(row.capabilities.officialRefresh ? "Run provider to refresh quota" : "Read local sessions")
                }
              }
            }
            if let cooldown = row.cooldown, cooldown.remainingSeconds > 0 {
              Label("Cooling until \(cooldown.until.formatted())", systemImage: "clock")
                .foregroundStyle(.secondary)
            }
            if row.quota.isEmpty && row.localUsage == nil {
              Text("No usage recorded.").foregroundStyle(.secondary)
            }
            ForEach(row.quota, id: \.bucketID) { bucket in
              QuotaObservation(bucket: bucket)
            }
            if let metrics = row.localUsage {
              LocalObservation(metrics: metrics)
            }
          }
        }
      } else {
        Label("Couldn’t read saved usage.", systemImage: "exclamationmark.triangle")
      }
    } header: {
      Text(title)
    } footer: {
      Text(footer)
    }
  }
}

private struct QuotaObservation: View {
  let bucket: QuotaBucket

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(bucket.label)
        AccountBadge(text: bucket.freshness.rawValue.capitalized, color: color)
        Spacer()
        if bucket.disabled == true {
          Text("Disabled")
        } else if let percent = bucket.remainingPercent {
          Text("\(percent.formatted())% remaining").monospacedDigit()
        } else if let amount = bucket.remainingAmount {
          Text("\(amount.formatted()) \(bucket.remainingUnit ?? "") remaining")
        } else {
          Text("Remaining unknown")
        }
      }
      if let percent = bucket.remainingPercent, bucket.disabled != true {
        ProgressView(value: percent, total: 100).accessibilityLabel("Quota remaining")
      }
      HStack {
        if let date = bucket.observedAt { Text("Observed \(date.formatted())") }
        Spacer()
        if let date = bucket.resetsAt { Text("Resets \(date.formatted())") }
      }
      .font(.caption).foregroundStyle(.secondary)
    }
  }

  private var color: Color {
    switch bucket.freshness {
    case .fresh: .green
    case .expired, .stale: .orange
    case .cached, .unknown: .secondary
    }
  }
}

private struct LocalObservation: View {
  let metrics: LocalUsageMetrics

  var body: some View {
    DisclosureGroup("Local Usage") {
      metric("Sessions", metrics.sessionCount)
      metric("Total tokens", metrics.totalTokens)
      metric("Input tokens", metrics.inputTokens)
      metric("Output tokens", metrics.outputTokens)
      metric("Cached input", metrics.cachedInputTokens)
      metric("Cache creation", metrics.cacheCreationInputTokens)
      metric("Reasoning tokens", metrics.reasoningTokens)
      metric("Context window", metrics.contextWindowSize)
      if let percent = metrics.contextRemainingPercent {
        LabeledContent("Context remaining", value: "\(percent.formatted())%")
      }
      if let cost = metrics.estimatedCostUSD {
        LabeledContent("Estimated cost", value: cost.formatted(.currency(code: "USD")))
      }
      if let date = metrics.lastActivityAt {
        LabeledContent("Last activity", value: date.formatted())
      }
    }
  }

  @ViewBuilder private func metric(_ label: String, _ value: Int?) -> some View {
    if let value { LabeledContent(label, value: value.formatted()) }
  }
}
