#!/usr/bin/env bash
set -euo pipefail

source_dir=$(cd "$(dirname "$0")" && pwd)
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/voicegarden-network-spike.XXXXXX")
printf 'Spike source, build and logs: %s\n' "$work_dir"
cp -R "$source_dir"/. "$work_dir/"
cd "$work_dir"

team=${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to the team for your Apple Development certificate.}
xcodegen generate
xcodebuild -project VoiceGardenNetworkSpike.xcodeproj -scheme VoiceGardenNetworkSpike \
    -derivedDataPath Build DEVELOPMENT_TEAM="$team" build > build.log 2>&1
app="$work_dir/Build/Build/Products/Debug/VoiceGardenNetworkSpike.app"
extension="$app/Contents/PlugIns/SpikeProvider.appex"
codesign --verify --deep --strict "$app"
codesign -d --entitlements - "$extension" > entitlements.log 2>&1

cleanup() {
    for pid in "${server_pid:-}" "${log_pid:-}"; do
        if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
        fi
    done
    pluginkit -r "$extension"
}
trap cleanup EXIT
python3 -u - <<'PY' > loopback.log 2>&1 &
from http.server import BaseHTTPRequestHandler, HTTPServer

class ProbeHandler(BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(200)
        self.end_headers()

HTTPServer(("127.0.0.1", 48321), ProbeHandler).serve_forever()
PY
server_pid=$!
pluginkit -a "$extension"
/usr/bin/log stream --style compact --predicate 'subsystem == "org.voicegarden.networkspike"' > unified.log 2>&1 &
log_pid=$!
if [[ ${1:-} == --speech ]]; then
    caller=extension-synthesis
    open -W -n -a "$app" --stderr "$work_dir/host.log" --args --speech
else
    caller=extension-factory
    open -W -n -a "$app" --stderr "$work_dir/host.log"
fi
cat host.log loopback.log unified.log
if ! grep -Eq "caller=$caller .*url=https://example.com/ http=200" unified.log ||
   ! grep -Eq "HEAD /$caller HTTP/1.1\" 200" loopback.log; then
    echo "No confirmed round trip for $caller. See the logs above." >&2
    exit 1
fi
