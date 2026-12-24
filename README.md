<p align="center"><img src="docs/img/icon.png" width="96" alt=""></p>

# Falciot Vola

**Vola** (Visual Operations Lab for APIs) is a free, open source, native API client for macOS. It sends REST, GraphQL
and Business Central (OData) requests from a real Mac app, keeps your collections as plain files in a folder you
choose, and keeps them up to date by itself: no account, no cloud, no telemetry.

**[Website](https://xjrcode.github.io/falciot-vola/)** · **[Download](https://github.com/xjrcode/falciot-vola/releases/latest)** · [Changelog](CHANGELOG.md) · [Buy me a coffee](https://buymeacoffee.com/xjrcode)

![Vola: a request and its JSON response, side by side](docs/img/hero-light.png)

## Contents

- [It keeps itself up to date](#it-keeps-itself-up-to-date)
- [Collections](#collections) · [Environments and secrets](#environments-and-secrets) · [Requests](#requests) · [Responses](#responses)
- [GraphQL](#graphql) · [Business Central](#business-central) · [Import and export](#import-and-export) · [AI assistants (MCP)](#ai-assistants-mcp)
- [Utilities](#utilities) · [Look and feel](#look-and-feel) · [Install](#install) · [Build it yourself](#build-it-yourself) · [Privacy](#privacy)

## It keeps itself up to date

An API changes; your client should notice. Vola reads the source again instead of trusting a copy made months ago.

- **OpenAPI and Swagger.** Import a specification from its URL (File › Import, or New Collection from Swagger in the
  sidebar's "+" menu) and the collection remembers where it came from. Each
  time you open it, the document is downloaded again in the background: new endpoints are added, your own changes are
  never touched, and endpoints that were removed are listed so you decide what to do with them.
- **GraphQL schemas.** A module fetches its schema in the background the first time you open it, so completion and
  the assistant match the server. One button reloads it.
- **Business Central.** Companies, API routes and `$metadata` are read from your own environment, not from a built-in
  list. Publish a new extension API and it is there.
- **The app.** Vola updates itself, signed and notarised, and the update window tells you what changed since your
  version.

## Collections

- **Plain YAML files, not a database.** One file per collection, in a folder you pick. Put it in git or a synced
  folder and review changes like code.
- **Folders** pass headers and authentication down to their requests; **groups** keep many collections tidy.
- **Search** across the requests of a collection, a sidebar in three densities, and a bulk edit for many requests at
  once.
- **Notes** in Markdown on every request, saved in the collection file.

```yaml
type: collection.vola
name: Open-Meteo
collection:
- name: Current weather
  method: GET
  url: '{{ _.base_url }}/v1/forecast'
  parameters:
  - name: latitude
    value: '{{ _.lat }}'
```

## Environments and secrets

![The variables of an environment, with one marked as secret](docs/img/environment-variables.png)

- **A base environment and overrides.** Shared values in the base environment; each environment changes only what
  differs.
- **Variables you can see.** `{{ _.base_url }}` shows as a pill in any field, the resolved URL is visible before you
  send, and a variable that is not defined turns orange. Typing `{{` completes the names.
- **Secrets you cannot.** Mark any variable as secret with its padlock; passwords and tokens are kept encrypted, never
  in the clear in the collection file. Vola's own exports seal them with a password you choose.
- **Chained requests.** Use the response of one request (its body, a header) as a value in another.

## Requests

- **Methods:** the usual verbs and QUERY, for safe requests with a body.
- **Bodies:** JSON, XML, URL-encoded and multipart forms, binary files and plain text, with variables anywhere.
- **Authentication:** Basic, Bearer, API key, OAuth 2.0, Digest and NTLM, per request or inherited from the folder or
  the collection.
- **Cookies:** a cookie jar per collection, with per-request control over sending and storing.
- **Quick requests.** Press ⌘T, paste a URL and send: the full editor in its own tab, with nothing to name or save.
  What you sent stays under "Quick Requests".
- **Tabs** on top or on the side, grouped by collection; Ctrl-Tab goes back to the tab you used last.

## Responses

- Formatted and coloured JSON, XML, HTML and YAML with folding; previews for HTML, images and PDF.
- JSON and plain text are shown whole, whatever their size.
- Filter in place with jq, JSONPath or XPath, and find text in any section with ⌘F.
- Headers, cookies, timings and a history per request.
- **Dates explain themselves:** how long ago each one was beside it, and its moment in UTC and in your time zone when the
  pointer rests on it, in the body, the headers, the cookies and the timeline.
- A JWT, Base64 or percent-encoded value opens decoded from its context menu.
- Export the body, an HTTP debug log or a HAR file.

## GraphQL

![The GraphQL editor](docs/img/graphql-light.png)

- A **module** holds the endpoint, its credentials and its schema in one place, shared by all its operations.
- The **editor** colours the query, underlines names that do not exist and completes fields, arguments and enum values
  from the schema.
- The **assistant** builds the query for you: tick fields, fill arguments, done.

![The GraphQL assistant](docs/img/graphql-assistant-light.png)

## Business Central

![The Business Central assistant](docs/img/business-central-assistant.png)

- A **module** keeps the tenant, the environment, the company and the OAuth 2.0 client credentials together. Vola
  finds the companies and the published API routes by itself.
- It reads the **`$metadata`** of the standard API v2.0, of your extension APIs and of OData V4 web services.
- The **assistant** writes the request: list, get one, create, update, delete or call a bound action, with `$select`,
  `$filter`, `$orderby`, `$top` and nested `$expand`, where every expanded relation has its own fields, filter and
  inner expands.
- Any request can be turned into a Business Central one from its method menu.

## Import and export

| Import from | Export to |
| --- | --- |
| Insomnia, Postman, Hoppscotch (a whole workspace from its .zip), RapidAPI, OpenAPI / Swagger (file or URL), cURL, HAR, WSDL | Vola, Insomnia v5, Postman v2.1 |

Everything is read on your Mac; nothing is uploaded.

## AI assistants (MCP)

Vola has a local [Model Context Protocol](https://modelcontextprotocol.io/) server, off until you switch it on in
Settings › MCP.

- An assistant on your Mac (Claude Code, Codex or another MCP client) can find, send, create and update requests and
  read the responses.
- It cannot delete anything, and secrets reach it as `(hidden)`.
- It listens on your Mac only, behind a token; Settings › MCP connects Claude Code or Codex with one click, or copies
  the line to do it by hand.

## Utilities

A window of its own (Utilities menu, ⇧⌘U) for the small jobs around an API. Everything is worked out on your Mac and
nothing typed there is saved.

- **Convert:** Base64, URL, JSON strings, hexadecimal, HTML entities and Unix time.
- **Sign and verify:** JWT (read, verify, edit and sign again), hashes of a text or a file (MD5, SHA-1, SHA-256, SHA-384,
  SHA-512) compared with the one you were given, and HMAC signatures.
- **Generate:** UUID v4 and v7, random secrets and SSH keys.
- **From the Finder:** the "Show Hash in Vola" service on any file.

## Look and feel

- A real Mac app, built with SwiftUI and AppKit: light and dark, native menus and shortcuts.
- **Liquid Glass**, if you like it: the request and response bands as floating glass panels. Off by default.
- A translucent sidebar, your own code font and size, and the response under the request when the window is narrow.
- English, Spanish and Catalan.

The [website](https://xjrcode.github.io/falciot-vola/) shows all of it with more screenshots.

## Install

Download the `.dmg` (or the `.zip`) from the [latest release](https://github.com/xjrcode/falciot-vola/releases/latest),
open it and drag Vola to Applications. Requires macOS 26 or later on Apple silicon.

Vola is signed with a Developer ID and notarised by Apple, so macOS opens it without a warning.

### Updates

Vola can update itself, with [Sparkle](https://sparkle-project.org): Vola › Check for Updates…, or once a day if you say
yes when Vola asks on its second launch (Settings › General changes it). Only a new version is offered, never a rebuild
of the one you have, and only a download signed with Vola's own update key is installed. Each
update is signed and notarised like the first download.

## Build it yourself

You need macOS 26 with Xcode 26 or later. For development, check out
[falciot-core](https://github.com/xjrcode/falciot-core) beside this repository. SwiftPM uses that
checkout when it contains `Sources/FalciotOpenAPI`. Otherwise it requires Core 0.3.0 or later.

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

- **Credentials stay with their server.** Digest and NTLM answer only the server the request was sent to, credentials
  are not forwarded when a redirect leads elsewhere, and cookies go only to their own domain.
- **Your files, your call.** A request that would read a file from your Mac asks first; files you picked yourself are
  already allowed.
- **Careful previews.** HTML responses are previewed with JavaScript off and without a persistent store; XML is read
  without external entities.
- **Imported secrets.** Encrypted values in an imported file are never opened with your Mac's key.

## Support

Vola is free and open source. If it is useful to you, you can buy me a coffee:

[![Buy me a coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/xjrcode)

## Licence

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for the licences of Sparkle, Yams and LibYAML. Falciot Vola is an
independent project, not affiliated with any of the mentioned on this page.

Insomnia is a trademark of Kong Inc. Postman is a trademark of Postman, Inc. RapidAPI and Paw are trademarks of their
respective owner. Hoppscotch is a trademark of its respective owner. GraphQL is a trademark of The GraphQL Foundation.
OpenAPI is a trademark of The Linux Foundation. Swagger is a trademark of SmartBear Software, Inc. curl is a trademark
of Daniel Stenberg. Claude is a trademark of Anthropic, PBC. Apple, Mac and macOS are trademarks of Apple Inc. GitHub
is a trademark of GitHub, Inc. All other names are the property of their respective owners and are used only to
describe compatibility.