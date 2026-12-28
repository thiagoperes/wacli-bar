#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
export FIXTURE_HOME
FIXTURE_HOME=$(mktemp -d "$PWD/build/wa-ui-XXXXXX")
echo "$FIXTURE_HOME"
PYTHONPATH=Tests python3 -B -c 'from media import voice_note; from pathlib import Path; import os; voice_note(Path(os.environ["FIXTURE_HOME"]))'
swiftc -D LOCAL_HTTP -D MCP_TEST Access.swift MCP/*.swift HTTP/*.swift Connections.swift Setup.swift Client.swift Model.swift Mark.swift Devices.swift Panel.swift Tests/Startup.swift -o "$FIXTURE_HOME/startup"
"$FIXTURE_HOME/startup"
