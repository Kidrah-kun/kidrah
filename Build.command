#!/bin/bash
set -eu
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
node -e 'if (+process.versions.node.split(".")[0]<22) throw Error("Install Node 22 or newer")'
npm run build
echo "Build verified. Run npm start from this directory to launch Kidrah."
