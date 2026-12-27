#!/usr/bin/env bash
#
# Prove that an app kept in a subfolder of its repository is updated correctly:
# only commits touching the app's folder count as making the build stale, the
# risk check reads the app's own package.json, and the generated script merges
# at the root and then builds inside the folder. Nothing here touches your own
# repo.
#
# Usage: verify-app-dir.sh [path-to-electron-git-updater]
#   Exits 0 when every check passes, 1 on the first failure.

set -euo pipefail
PKG="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
LAB="$(mktemp -d)"; trap 'rm -rf "$LAB"' EXIT; cd "$LAB"

# electron is not loadable in a plain node process; these checks only shell out
# to git, so a stub is enough to import the module.
mkdir -p node_modules/electron
echo '{"name":"electron","version":"0.0.0","main":"index.js"}' > node_modules/electron/package.json
echo 'module.exports = {app:{},ipcMain:{removeHandler(){},handle(){}}}' > node_modules/electron/index.js
cp -R "$PKG" node_modules/electron-git-updater
rm -rf node_modules/electron-git-updater/.git node_modules/electron-git-updater/node_modules

commit() { git -c user.email=t@t -c user.name=t commit -qm "$1"; }

git init -q --bare origin.git
git clone -q origin.git repo 2>/dev/null
cd repo
mkdir -p app notes
# The build writes a marker, so the script's build step can be seen to run
# inside the app's folder.
echo '{"name":"demo","scripts":{"package":"touch built-here"}}' > app/package.json
echo '{}' > app/package-lock.json
echo 'first' > notes/readme.md
git add -A && commit init && git push -q origin HEAD:main
git branch -u origin/main -q
BUILT="$(git rev-parse HEAD)"

cd "$LAB" && git clone -q origin.git other && cd other
echo 'second' > notes/readme.md
git add -A && commit "notes only" && git push -q

check() {
  node -e '
const { checkForUpdates } = require("electron-git-updater/main");
checkForUpdates(process.argv[1], process.argv[2], "app").then((s) => {
  console.log(JSON.stringify({ behind: s.behind, risky: !!s.risky, reasons: s.reasons || [] }));
});' "$LAB/repo" "$BUILT"
}

fail() { echo "FAIL  $1"; exit 1; }
pass() { echo "PASS  $1"; }

cd "$LAB"
out="$(check)"
echo "$out" | grep -q '"behind":0' || fail "a commit outside the app counted as stale: $out"
pass "a commit outside the app's folder does not count"

cd "$LAB/other"
echo '{"name":"demo","scripts":{"package":"touch built-here","postinstall":"echo hi"}}' > app/package.json
git add -A && commit "app change" && git push -q

cd "$LAB"
out="$(check)"
echo "$out" | grep -q '"behind":1' || fail "a commit inside the app was not counted: $out"
pass "a commit inside the app's folder counts"
echo "$out" | grep -q 'postinstall' || fail "the risk check did not read app/package.json: $out"
pass "the risk check reads the app's own package.json"

# Back out the risky change, so the generated script goes all the way through.
cd "$LAB/other"
echo '{"name":"demo","scripts":{"package":"touch built-here"}}' > app/package.json
git add -A && commit "app change, safe" && git push -q

cd "$LAB"
node -e '
const fs = require("fs");
const { buildUpdateScript } = require("electron-git-updater/main");
fs.writeFileSync("update.sh", buildUpdateScript({
  repoPath: process.argv[1], appDir: "app", parentPid: 0, appName: "Demo",
  updater: { installed: "1.0.0", latest: "1.0.0", outdated: false },
}));' "$LAB/repo"
bash -n update.sh || fail "the generated script does not parse"
pass "the generated script parses"

# No terminal: the closing prompt reads EOF and the script exits.
bash update.sh </dev/null >script.log 2>&1 || true
[ "$(git -C repo rev-parse HEAD)" = "$(git -C repo rev-parse origin/main)" ] \
  || { cat script.log; fail "the script did not merge at the repository root"; }
pass "the script merges at the repository root"
[ -f repo/app/built-here ] || { cat script.log; fail "the build did not run inside the app's folder"; }
[ ! -f repo/built-here ] || fail "the build ran at the repository root"
pass "the script builds inside the app's folder"

echo
echo "ALL PASSED"
