<p align="center"><img src="docs/img/icon.png" width="96" alt=""></p>

# Falciot Vola

**Vola** (Visual Operations Lab for APIs) is a native API client for macOS. It sends REST and GraphQL requests from
a real Mac app, and keeps your collections as plain files in a folder you choose: no account, no cloud, no telemetry.

**[Website](https://xjrcode.github.io/falciot-vola/)** · **[Download](https://github.com/xjrcode/falciot-vola/releases/latest)** · [Buy me a coffee](https://buymeacoffee.com/xjrcode)

![Vola](docs/img/hero-light.png)

## What it does

- **Collections are files.** One YAML file per collection, in a folder you pick: put it in git or a synced folder and
  share it like any other file.
- **Environments** with variables you can see and reuse in any field, and secrets kept encrypted.
- **Quick requests** to try an endpoint without saving anything.
- **GraphQL** with schema-aware completion, and an assistant to build queries.
- **Readable responses:** formatted JSON and XML, headers, cookies, timings and a history per request.
- **Authentication:** Basic, Bearer, API key, OAuth 2.0, Digest and NTLM, per request or inherited from the folder.
- **Import** from Insomnia, Postman and RapidAPI, and from OpenAPI / Swagger, cURL, HAR and WSDL. **Export** to Vola,
  Insomnia or Postman.
- **MCP server** so an AI assistant can use your collections. It is off until you turn it on, never leaves your Mac
  and hides your secrets.
- English, Spanish and Catalan.

The [website](https://xjrcode.github.io/falciot-vola/) shows all of it with screenshots.

## Install

Download the `.dmg` (or the `.zip`) from the [latest release](https://github.com/xjrcode/falciot-vola/releases/latest),
open it and drag Vola to Applications. Requires macOS 26 or later on Apple silicon.

The app is not signed with an Apple Developer ID, so macOS blocks it the first time. Open System Settings › Privacy &
Security and choose "Open Anyway", or run:

```bash
xattr -dr com.apple.quarantine /Applications/Vola.app
```

### Updates

Vola can update itself, with [Sparkle](https://sparkle-project.org): Vola › Check for Updates…, or once a day if you say
yes when Vola asks on its second launch (Settings › General changes it). Only a new version is offered, never a rebuild
of the one you have, and only a download signed with Vola's own update key is installed. Because Vola is signed ad hoc
rather than with a Developer ID, Sparkle removes the quarantine flag from the version it installs, so macOS should open
it without asking again (tested only on a copy that was never quarantined; if macOS does ask, use the steps above).

## Build it yourself

You need macOS 26 with Xcode 26 or later.

```bash
./build-app.sh
```

That leaves `build/Vola.app`. To run the checks:

```bash
make test
```

How each part of the app behaves is written down in [MECHANICS.md](MECHANICS.md).

## Privacy

No account, no analytics, no crash reporting. Collections, environments and history are files on your disk. Besides
the requests you send, the only network traffic is the update check, and only if you allow it: once a day, one request
to GitHub carrying Vola's version and your language ([MECHANICS.md](MECHANICS.md), "Updates").

## Support

Vola is free and open source. If it is useful to you, you can buy me a coffee:

[![Buy me a coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/xjrcode)

## Licence

[Apache License 2.0](LICENSE). Vola.app includes Sparkle, under the MIT licence: see [NOTICE](NOTICE). Falciot Vola is an independent project, not affiliated with any of the products it
imports from or exports to.
