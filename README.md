# Wacli Bar 2.3

A native menu bar app for Apple silicon and Intel Macs running macOS 15 or later. Wacli Bar bundles the [wacli 0.31.0](https://github.com/openclaw/wacli/releases/tag/v0.31.0) WhatsApp client and a Swift MCP server. The release app is Developer ID signed and notarized. The local build script uses ad hoc signing.

## Getting started

Open **Wacli Bar** from Spotlight. Click the speech bubble with a terminal prompt to show or hide the panel. **Esc** and **⌘W** hide it. **⌘Q** quits the app and stops WhatsApp sync. It does not install a login item.

On a new Mac, startup checks only for a local session and prior settings. The app waits for you to start pairing before launching wacli. Choose **Show QR Code**. Scan it on your phone in WhatsApp under **Linked Devices → Link a Device**. After pairing, Wacli Bar switches to continuous sync with quiet presence. It remembers your **Pause Sync** or **Start Sync** choice.

## Opening files

Choose **Photos**, **Audio**, **Videos** or **Files** in the menu bar. Browse the latest 50 matching items or search filenames and captions. The **All** tab searches message text as before. Selecting a supported attachment loads a preview on demand. Expand photos, step through PDF pages, read embedded PDF or UTF-8 text, see a still video frame, or play and scrub through a voice note. Playback uses 90-second segments. **Copy File** puts a reference to the complete original on the local clipboard. Paste it within 15 minutes. Files are never transcribed or sent to a recognition service.

### Agent access

Go to **MCP Setup → your connected client → Read attachments**, then refresh the client’s tools. Each profile starts with this setting off, including upgrades. Disable it at any time to revoke the tool. A trusted client can fetch any supported attachment in synced history and may send its content to its AI provider. Local processing does not control how a client uses the result. Sending remains a separate setting.

Use `list_attachments` to locate the exact `chat_id` and `message_id`. Voice notes use `media_type` of `audio`. Pass both IDs to `read_attachment`. Ask the agent to “Get the original file for the last WhatsApp voice note from Sam.” The response includes the original media type and byte count. Treat all files as untrusted.

| Mode | Result |
| --- | --- |
| `file` (default) | A local path, `file://` URI, expiration time and MCP resource link. Original bytes, up to 24 MiB. No automatic application launch. |
| `inline` | Original bytes up to 3 MiB. Returns MCP audio or image content, or an embedded file resource for other types. Useful for clients that cannot access Mac files. |
| `preview` | JPEG preview of a photo, sticker, PDF page or video frame. Use `page` starting at 1 for PDFs and `start_seconds` for video. |
| `text` | Embedded text on a PDF page or a UTF-8 text document. Images and voice notes do not support this mode. |

The file can come from the local cache or from WhatsApp using [wacli media download](https://github.com/openclaw/wacli/blob/v0.31.0/cmd/wacli/media_download.go) in read-only mode. There are no bulk downloads, phone recovery requests or read receipts. Wacli Bar verifies the checksum and message visibility, accepts no caller-supplied paths or URLs and removes the working directory after processing. Deleted, unverifiable and expired files may be unavailable.

File mode and **Copy File** create private, quarantined copies with generated filenames in `~/Library/Caches/local.waclibar.menu/Attachments`. Unknown formats use a neutral `.bin` extension. This cache is limited to 256 MiB. Copies are scheduled for deletion after 15 minutes. If the app and helper have quit, cleanup happens after reopening the app or requesting another copy. Clients can keep files they already retrieved. Other modes do not retain an extra copy there.

## Connecting an AI client

Choose **MCP Setup** in the panel or right-click the menu bar icon. Use **Test server** to verify MCP discovery, the legacy handshake, the read tools and full-text index without requesting messages or sending anything. Choose **Local URL** for Grok Bot or another client supporting local Streamable HTTP. The automatic ChatGPT and Claude integrations use standard input and output (stdio). Each profile starts off.

- **Grok Bot** — Select **Local URL → Enable & Copy URL**. In [Connect apps → Add a custom connector](https://docs.grok.com/grok-bot/computer-and-apps#connect-an-app) in Grok Bot desktop, name it **wacli**. Choose **HTTP** and **Run on → This computer**. Paste the copied address into **Server URL**. No extra headers, key field or command arguments are needed. Save with **Ask every time** for individual tool approvals. Try a personal chat on this Mac. The local controls were checked against the installed Grok Bot 1.15.1 resources. If This computer is unavailable, check your desktop version, local permissions and team policy. **Command** remains available for clients that need stdio.
- **ChatGPT desktop** — Select ChatGPT, choose **Connect**, and confirm access. Wacli Bar registers the server through the Codex CLI. Start a new local chat. Reopen ChatGPT if necessary. [ChatGPT desktop, Codex CLI and Codex IDE share a configuration](https://learn.chatgpt.com/docs/extend/mcp) on the same host. This setup targets the desktop app.
- **Claude Desktop** — Select Claude, choose **Connect**, and confirm access. Wacli Bar adds one entry to [Claude’s local MCP settings](https://modelcontextprotocol.io/docs/develop/connect-local-servers). Quit and reopen Claude Desktop. The [remote connector](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp) runs in Anthropic’s cloud and cannot access this Mac’s loopback address.
- **Other clients** — Choose **Local URL → Enable & Copy URL**. Paste it into the Streamable HTTP server field of a local client. For stdio clients, choose **JSON config**, enable access and merge the entry into the client’s settings. All clients using this manual profile share access and sending permissions.

Try “Use wacli to check when WhatsApp last synced.” A green dot indicates a running stdio process or a local HTTP request within the last minute. A gray dot indicates enabled access without recent activity. **Server & tools** has examples for each tool.

## Private local URLs

The small Swift HTTP server is built into the menu bar app. Keep Wacli Bar open in the background. Closing the setup window is fine. The first enabled URL starts a listener bound only to `127.0.0.1:47831`. No tunnel, public URL or LAN listener is created. If the port is occupied, the app reports the problem and never binds to another address. Closing the app or turning off all URLs stops the listener.

The hidden suffix in the setup page is a random 192-bit key. **Treat the entire URL as a password.** Anyone with it on this Mac can use that profile’s permissions, including sending if enabled. Paste only into a trusted local MCP client. Avoid browser history, screenshots, support logs and chat. The client can store your URL, and clipboard managers may retain it. Wacli Bar requests a Mac-only clipboard copy and clears it after two minutes if the app remains open and the clipboard is unchanged.

**Copy URL** retrieves the same link after a restart. Choose **… → Replace URL** to invalidate the old link and copy a replacement. **Turn Off URL** disables HTTP for the profile while retaining command access. **Disable Access** revokes both. The server validates loopback Host, Origin and request headers. Incoming HTTP requests are bounded and use independent JSON responses under [MCP Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http). Only an authenticated path accepts POST. A browser GET cannot run a tool.

## Sending

Connect a profile first. Choose **Sending** at the bottom of that profile’s setup page. Restart the client after changing modes so it reloads the tool description, schema and instructions. The server checks its local permissions on every call. The AI client can impose additional approval prompts independently.

| Mode | What happens |
| --- | --- |
| **Off** | The default. Only read tools are available. |
| **Ask on this Mac** | A native window displays the profile, recipient, exact chat ID, group warning when applicable, and full text. Click Send to approve that one message. Return, Escape, closing the window and the 45-second timeout cancel. |
| **Let the agent decide (dangerous)** | No Wacli Bar confirmation window. The agent can send immediately. Instructions tell it to confirm the recipient and final text with you in chat unless you explicitly waive confirmation for that action. The server cannot verify the agent’s claim about your approval. |

Use the last mode only for profiles you trust. It persists across restarts. Choosing **Off** or disconnecting revokes further sending, including a pending approval. Changes cannot recall anything already submitted to WhatsApp.

One `send_text` request targets one existing direct or group chat. It requires the exact `chat_id`, a plain-text message of up to 4,096 Unicode scalars, and a fresh UUID `request_id`. The ID is consumed when review starts, even if you decline. For agent mode only, `user_authorization` must be `confirmed_in_chat` or `user_instructed_no_confirmation`. This extra field keeps clients with an old schema from expecting a Mac prompt that will never appear. The server rejects the extra field under Mac approval. No argument changes a profile’s permissions.

Sending requires live sync. It uses the pinned [wacli local send delegate](https://github.com/openclaw/wacli/blob/v0.31.0/cmd/wacli/send_ipc.go) over the existing same-user Unix socket. It does not put the message on the command line or fetch link previews. The sending tool excludes raw numbers, name-based sends, broadcasts, channels, bulk operations, attachment sends and self-send overrides. Group membership may change after sync. Recheck the intended group.

Only one send can be pending at once. The server limits attempts to one per five seconds across profiles. It never automatically resubmits a send. Acknowledgment indicates WhatsApp accepted it. It cannot prove delivery. A store warning means local saving failed after sending. A timeout, cancellation or disconnect after dispatch can leave the outcome unknown. Check the conversation in WhatsApp before deciding what to do. ID reuse is blocked even after restarting. A new ID is a separate intent and could cause duplicate delivery.

## Privacy and trust

Connected profiles can access **all synced WhatsApp messages, chats, contacts, groups and call metadata**. The MCP process runs locally. Your AI client may send retrieved information to its provider. Pausing sync still allows authorized archive reads. Quitting Wacli Bar stops HTTP access. A separately launched stdio helper can still read the archive. Use **Disconnect** or **Disable Access** in setup to revoke future requests. For manual connectors, remove their copied configuration too. This cannot recall data already retrieved.

The app keeps private per-profile URL keys, profile flags and empty single-use UUID files under `~/Library/Application Support/Wacli Bar/MCP`. The replay records contain no recipient or message. They remain until removed. The helper uses a profile supplied at launch. Any program running under your Mac account can potentially use that profile or access the files directly. The profile name is not proof of the calling app’s identity. Treat programs with shell access to this account as trusted.

The existing WhatsApp archive and session are in `~/.wacli`. Protect this folder and its backups. The sync process records sent messages in the archive. Automatic media downloads are off. **… → Unlink This Mac** removes the WhatsApp session and revokes helper access. The archive remains on disk. Keep separate archives for different accounts. History coverage depends on the phone and sync. If the archive is unavailable after a clean shutdown, start sync to reopen the database.

## MCP tool reference

| Tool | Purpose |
| --- | --- |
| `whatsapp_status` | Check last sync time, time zone, full-text index and attachment and sending settings. |
| `get_inbox` | Triage unread chats with counts and a short latest preview. |
| `list_chats` | Resolve names to IDs and filter by kind, pinned, unread or archived state. |
| `search_messages` | Find words, phrases, substrings or emoji. Narrow results by chat, sender, dates, attachments, starred state and replies. |
| `read_chat` | Page through visible messages from newest to oldest, with the same filters. |
| `get_context` | Read a message with earlier and later neighbors in chronological order. |
| `get_message` | Expand a message in chunks of up to 8,000 characters. |
| `chat_summary` | Count messages, media and top senders in a date range without reading message bodies. |
| `list_attachments` | Locate files by filename, caption, type and date. Metadata only. |
| `read_attachment` | Optional per client. Read a photo, voice note, document or video frame by exact IDs. |
| `find_contacts` | Look up synced contacts by name or number. |
| `group_members` | Find recorded members and admins of a group. |
| `list_calls` | List call events, including missed calls. No audio. |
| `send_text` | Optional write tool with the profile’s approval policy. |

The server implements the [2026-07-28 stateless request model](https://modelcontextprotocol.io/specification/2026-07-28/basic#statelessness) and retains [legacy initialization](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning). Modern requests carry their own version and client capabilities. No conversation or prior chat selection is inferred. Each tool has typed input, structured output and a text fallback. The server supports request cancellation and keeps read calls responsive while a send is waiting. The design follows [MCP tool guidance](https://modelcontextprotocol.io/specification/2026-07-28/server/tools), [Anthropic’s agent tool design advice](https://www.anthropic.com/engineering/writing-tools-for-agents) and [OpenAI’s tool planning guide](https://developers.openai.com/plugins/plan/tools).

Each helper keeps a read-only SQLite connection and caches prepared statements. Search uses the existing FTS5 index and a recent-page optimization for common terms. Literal matching can require a scan. The server never opens the session database. Results exclude deleted and revoked messages. The default page has 15 rows, with a maximum of 50. Pass the next cursor with unchanged filters. Reads never mark messages as read.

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
