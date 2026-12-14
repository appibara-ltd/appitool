---
layout: home

hero:
  name: appitool
  text: Unified Mobile Release & Store CLI
  tagline: Opinionated release orchestration, Fastlane-compatible code signing, and direct App Store Connect, Google Play & Firebase automation built in Swift 6.4.
  image:
    src: /logo.png
    alt: appitool
  actions:
    - theme: brand
      text: Get Started
      link: /guide/getting-started
    - theme: alt
      text: Command Reference
      link: /commands/overview
    - theme: alt
      text: llms-full.txt (AI Context)
      link: /llms-full.txt

features:
  - icon: 📦
    title: One Binary, Zero Dependencies
    details: No Ruby, no Bundler, no gems, no Node.js or Python. One native binary to download; it only calls the tools your platform already has (Xcode, your project's Gradle wrapper, git).
    link: /guide/getting-started
  - icon: 🌊
    title: 7-Stage Flow Pipeline
    details: Deterministic release lifecycle (setup → prebuild → build → postbuild → prerelease → release → postrelease) across iOS and Android with global error boundaries.
    link: /guide/flow-architecture
  - icon: 🔐
    title: Fastlane-Compatible Match
    details: 100% compatible AES-256-GCM (V2) & AES-256-CBC (V1) Git-backed code signing for Apple certificates/profiles and Android keystores.
    link: /guide/code-signing-match
  - icon: 🍎
    title: Apple Developer & TestFlight
    details: OpenAPI-powered App Store Connect client to manage apps, bundle IDs, 28 capabilities, certificates, profiles, devices, and TestFlight uploads.
    link: /commands/apple
  - icon: 🤖
    title: Google Play & Gradle Builds
    details: Build AAB/APK artifacts with product flavors and signing injection, inspect latest remote version codes, and upload to Google Play Console tracks.
    link: /commands/google
  - icon: 🔥
    title: Firebase Distribution & Auth
    details: Manage Firebase App Distribution releases and tester groups, plus list, search, export to CSV, and clean up Firebase Auth users.
    link: /commands/firebase
  - icon: ✅
    title: App Store Compliance Check
    details: Catch App Review rejection risks before you submit. Checks the project, a built IPA or a run on the iOS Simulator against the App Store Review Guidelines for a GREEN, YELLOW or RED verdict, with an optional semantic review by an agent or model.
    link: /commands/compliance
  - icon: 📣
    title: Smart Alerts & AI-Ready Docs
    details: Automated Slack and E2E-encrypted KokoNo (X25519 + AES-256-GCM) webhook alerts, plus machine-readable /llms.txt and /llms-full.txt context files.
    link: /commands/slack
---

## Quick Install

appitool is a single native binary: no Ruby, Bundler, gems, Node.js, or Python to install or keep in sync. Install the latest release binary on macOS (Apple Silicon `arm64`) or Linux (`x86_64`, `arm64`):

```bash
curl -fsSL https://raw.githubusercontent.com/appibara-ltd/appitool/main/install.sh | bash
```

Verify the installation (you can also use the `aptl` shorthand symlink):

```bash
appitool --version
```

## Release Flow at a Glance

```bash
# Run automated iOS release flow for App Store / TestFlight
appitool flow ios -d appstore

# Run automated Android release flow via Firebase App Distribution
appitool flow android -d adhoc

# Simulate and validate configuration without mutating files or uploading
appitool flow ios --dry-run
```

## AI & LLM Integration

This documentation site exposes structured plain-text context files following the [llmstxt.org](https://llmstxt.org/) specification so coding assistants and agents can ingest the full CLI specification accurately:

- [`/llms.txt`](/llms.txt) — Structured index of all guides and command pages.
- [`/llms-full.txt`](/llms-full.txt) — Single-file consolidated Markdown documentation covering every command, flag, `.env` variable, and architecture detail.
