<p align="center">
  <a href="https://github.com/agents-tools/app">
    <img src="https://raw.githubusercontent.com/agents-tools/.github/fc8a2fc1b9d5dcea39788d0c70cd35dded2673ea/profile/assets/icon.png" width="160" alt="agents organization mark">
  </a>
</p>

<h1 align="center">Agents App</h1>

<p align="center">
  Manage agent skills, instructions, and configuration in a native macOS app.
</p>

<p align="center">
  <a href="https://github.com/agents-tools/app/actions/workflows/check.yml"><img src="https://github.com/agents-tools/app/actions/workflows/check.yml/badge.svg?branch=master" alt="Check"></a> ·
  <a href="https://github.com/agents-tools/app/releases/latest">Latest release</a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#features">Features</a> ·
  <a href="#development">Development</a>
</p>

## Install

Agents App requires macOS 15 or later and supports Apple silicon and Intel Macs.

```sh
brew install --cask agents-tools/tap/agents-app
```

You can also download the notarized universal ZIP from the
[latest GitHub release](https://github.com/agents-tools/app/releases/latest).
Unzip it, move `Agents App.app` to Applications, and open it. The release also
provides a SHA-256 checksum for the ZIP.

## Quick start

1. Open **Agents App** and select **User Configuration** in the scope picker to
   work with user-level configuration.
2. For a project, open **Scope Actions**, choose **Add Project…**, and select
   the project directory. Pick that project in the scope picker to inspect and
   manage its configuration. The project list is stored in app preferences.
3. Open **Skills** to browse the selected scope. Choose **Add from Source…** to
   inspect a source and select the content you want. Review the proposed
   changes, then apply them. Open **Instructions & Rules** to
   inspect instruction mappings and preview or copy named prompts.

## Features

- Browse skills and configuration by client, inspect installed components, and
  check deployment status and diagnostics.
- Edit declarations in forms, review updates and removals, or restore content
  from the lockfile. Create a local skill or project instructions from a preview.
- Subscribe to sources, inspect file differences, and mark reviewed content as
  read. Import supported configuration through a review step.
- Inspect MCP server settings and choose **Test Connection…** to test a server.
  From **Overview**, choose **Detect Clients…** to inspect installed clients,
  observed versions, PATH coverage, and configuration locations.
- Back up and restore local sessions and configuration for Codex, Claude Code,
  and Gemini CLI, with optional project configuration.
- Open **Accounts → Credentials** to save and switch desktop logins or manage
  separate CLI profiles. Switching the Mac login also affects the default CLI.
  Claude Desktop session switching is unverified.
- Open **Accounts → Usage** to see saved quotas and token counts offline.
  Choose **Refresh** on a CLI profile to request current observations.
- Use optional on-device assistance on macOS 26 or later to explain selected
  skills and configuration changes, translate skill descriptions, or summarize
  updates when the system model is available.

## Development

Open `Agents.xcodeproj` in Xcode 27 and select the `AgentsApp` scheme. The
project uses Swift 6, includes app and unit-test targets, and pins
[Agents Core](https://github.com/agents-tools/agents-core) to a full commit. That
revision must be available for package resolution. Local Debug builds use ad
hoc signing.

- [Application behavior](Documentation/Application.md) covers data ownership,
  action boundaries, and operation lifetime.
- [Release procedure](Documentation/Release.md) covers signing, notarization,
  publication, and distribution verification.
- [Agents CLI](https://github.com/agents-tools/cli) documents the command-line
  interface.
