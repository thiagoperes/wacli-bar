<p align="center">
  <img src="docs/images/app-icon.png" width="92" alt="">
</p>

<h1 align="center">Wacli Bar</h1>

<p align="center">
  Search WhatsApp from the Mac menu bar and connect an AI assistant over local MCP.<br>
  Built in Swift on top of <a href="https://github.com/openclaw/wacli"><strong>OpenClaw’s wacli</strong></a>.
</p>

<p align="center">
  <strong><a href="https://github.com/thiagoperes/wacli-bar/releases/download/v2.3.0/Wacli-Bar-2.3.dmg">Download for Mac</a></strong> ·
  <a href="https://github.com/thiagoperes/wacli-bar/releases/latest">Release notes &amp; checksum</a> ·
  <a href="docs/guide.md">User guide</a> ·
  <a href="CONTRIBUTING.md">Build from source</a>
</p>

<p align="center">
  <img src="docs/images/overview.png" alt="Wacli Bar showing sample messages and the Grok Bot setup page with attachment access and sending turned off.">
</p>

## Get started

**macOS 15 or later** · Apple silicon and Intel · Developer ID signed and Apple-notarized app

1. Open the [disk image](https://github.com/thiagoperes/wacli-bar/releases/latest), drag **Wacli Bar** to **Applications**, then launch it.
2. Click the speech bubble in the menu bar and choose **Show QR Code**. On your phone, open **WhatsApp → Linked Devices → Link a Device** and scan the code.
3. Search your synced messages or choose **Photos**, **Audio**, **Videos** or **Files**. Play a voice note, preview a PDF or copy the original file. Wacli Bar never transcribes audio.

Click the menu bar icon again or press **Esc** to hide the panel. Sync continues in the background. **⌘Q** quits the app.

## Connect an assistant

You can use the menu bar on its own. To give an assistant access, open **MCP Setup**, choose a client and follow the steps on screen. The built-in [Model Context Protocol](https://modelcontextprotocol.io/) server supports stdio and Streamable HTTP on this Mac.

| Client | Setup |
| --- | --- |
| ChatGPT desktop / Codex | Choose **Connect** with the Codex CLI installed. |
| Claude Desktop | Choose **Connect**, then restart Claude. |
| Grok Bot desktop | Choose **Local URL → Enable & Copy URL**. In the custom connector, choose **HTTP → This computer**. |
| Other local clients | Copy a private loopback URL or a stdio JSON configuration. |

Start with one of these questions using the [12 read tools](docs/guide.md#mcp-tool-reference).

> Which unread chats mention Saturday’s hike? Show me the messages around the meeting time.

> Find the most recent PDF in the design group. Who shared it and when?

**Access starts off.** A connected profile can read your whole synced archive. Your AI client may share results with its provider. Keep the local URL private and use **Disconnect** or **Disable Access** to revoke access. [Review privacy and storage](docs/guide.md#privacy-and-trust).

Two extra tools are off by default for each profile. [Read attachments](docs/guide.md#agent-access) lets a client retrieve original files. [Sending](docs/guide.md#sending) lets it send text to existing chats. Choose **Ask on this Mac** to review each recipient and message. **Let the agent decide** permits immediate sends without a Mac prompt.

## Development

The build script verifies the pinned wacli download and builds a universal app. With Xcode and its command line tools installed, run

```sh
git clone https://github.com/thiagoperes/wacli-bar.git
cd wacli-bar
./build.sh
```

The local build is ad hoc signed. See [Contributing](CONTRIBUTING.md) for the code map, test suites and distribution steps. Please [report security issues privately](SECURITY.md).

## Credits and license

Thank you to [Peter Steinberger](https://github.com/steipete) and the [OpenClaw contributors](https://github.com/openclaw/wacli/graphs/contributors) for **[wacli](https://github.com/openclaw/wacli)**. It handles device linking, sync, the local archive, media downloads and message delivery. Wacli Bar adds the macOS interface, previews, permissions and Swift MCP server.

The app bundles [wacli 0.31.0](https://github.com/openclaw/wacli/releases/tag/v0.31.0) with its [original MIT license](licenses/wacli-MIT.txt). Thanks also to [whatsmeow](https://github.com/tulir/whatsmeow), the library wacli uses for the WhatsApp Web protocol.

Wacli Bar is an independent, unofficial project released under the [MIT License](LICENSE). It is unaffiliated with OpenClaw, WhatsApp and Meta.
