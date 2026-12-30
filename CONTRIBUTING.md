# Contributing to Wacli Bar

For issues in the menu bar, previews, client setup or Swift MCP server, [open an issue here](https://github.com/thiagoperes/wacli-bar/issues). If you can reproduce a problem in the standalone CLI, check [OpenClaw’s wacli issues](https://github.com/openclaw/wacli/issues) first.

Use invented names and messages in examples. Omit real archives, QR codes, attachment files, phone numbers, private URLs and unredacted logs. For security reports, see [SECURITY.md](SECURITY.md).

## Find your way around

| Area | Start here |
| --- | --- |
| Menu bar and sync | [Main.swift](Main.swift), [Panel.swift](Panel.swift), [Model.swift](Model.swift), [Client.swift](Client.swift) |
| Client setup and access | [Setup.swift](Setup.swift), [Connections.swift](Connections.swift), [Access.swift](Access.swift) |
| Tools and archive reads | [MCP/Tools.swift](MCP/Tools.swift), [MCP/Archive.swift](MCP/Archive.swift) |
| Local transports | [MCP/Server.swift](MCP/Server.swift), [HTTP](HTTP) |
| File handling | [MCP/Media.swift](MCP/Media.swift), [MCP/MediaFiles.swift](MCP/MediaFiles.swift) |
| Text sending | [MCP/Sending.swift](MCP/Sending.swift), [ConfirmSend.swift](ConfirmSend.swift) |

Keep pull requests focused. Describe the user-visible change, add a synthetic regression case where practical and include the tests you ran. If you change a tool or permission, update the [user guide](docs/guide.md) and check what a disconnected client can still do.

## Build and tests

Use macOS 15 or newer with Xcode, its command line tools and Python 3 for the tests. Run `./build.sh`. The first build downloads the pinned universal wacli release, verifies its digest and signing identity, compiles the Swift components for both CPU architectures, then signs and verifies `build/Wacli Bar.app`. No Homebrew, Node or Go runtime is required. The upstream MIT license is bundled. Review the private send protocol before updating wacli.

Run the following from the source directory. The tests use isolated temporary homes and synthetic data.

```sh
python3 Tests/integration.py
python3 Tests/agent_eval.py
python3 Tests/send_safety.py
python3 Tests/http_integration.py
python3 Tests/media.py
python3 Tests/media_http.py
Tests/startup.sh
```

The first suite includes a 100,000-message benchmark. If the Codex CLI is on PATH, it exercises client installers with dummy configurations. Timings include local JSON and pipe I/O after startup. They exclude inference, pairing and network sync. The second suite tests retrieval workflows, pagination, Unicode, validation and revocation. The send suite uses a fake approval process and fake Unix socket. It checks both sending modes, cancellation, ambiguous outcomes and duplicate protection without contacting WhatsApp.

The HTTP suite starts a temporary server on a random loopback port using the same synthetic archive. It checks listener scope, version handling, browser isolation, tool discovery, simultaneous calls, request cancellation, simulated sends, URL rotation, restart and revocation.

For the optional SDK interoperability check, make `@modelcontextprotocol/sdk` available to Node in the source directory. The test was verified with version 1.32.3. Run `WACLI_TEST_SDK=Tests/http-check.mjs python3 Tests/http_integration.py`. Node is only needed for this optional check.

The media suites generate offline test images, PDFs and synthetic Ogg Opus speech. They exercise stdio, HTTP, typed image and audio responses, byte-for-byte original files, local playback decoding, privacy checks and cached media through the bundled CLI. The startup test renders example screens under `build/` and checks first-run behavior and grant revocation.

## Making a distribution build

Build with `./build.sh` first. Use a Mac with full Xcode, an Apple Developer account configured in Xcode and access to Developer ID signing. Set `APPLE_TEAM_ID` and `DEVELOPMENT_IDENTITY` to the team ID and the full Apple Development certificate name in your local shell. Run `Packaging/archive.sh` from the source directory. The script prints the directory containing the archive and export options. In that directory the following command submits the app to Apple for notarization.

```sh
xcodebuild -exportArchive -archivePath "$PWD/Wacli Bar.xcarchive" -exportPath "$PWD/export" -allowProvisioningUpdates -exportOptionsPlist "$PWD/upload.plist"
```

Once Apple accepts the submission, export the notarized app. If Xcode reports that processing is still underway, retry this export later.

```sh
xcodebuild -exportNotarizedApp -archivePath "$PWD/Wacli Bar.xcarchive" -exportPath "$PWD/notarized"
```

With dmgbuild 1.6.5 on your PATH, run `Packaging/package.sh "/path/to/distribution-directory"` from the source directory to validate the notarized app and package a disk image and ZIP. Signing and notarization cover the app and its helpers. The DMG has a checksum and no separate signature.
