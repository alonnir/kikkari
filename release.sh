#!/bin/bash
# Kikkari: encrypt the game page and publish it to GitHub Pages.
#
#   bash release.sh           build, check, preview, then ask before publishing
#   bash release.sh build     build and check only (nothing is committed)
#   bash release.sh link      print a personal link that opens the game without a password
#   bash release.sh rotate    make a new master key (every remembered device and old link starts again)
#
# The readable game lives in src/index.html and the passwords in src/passwords.json.
# Neither may ever be committed: this repository is public.
#
# Keep this file plain ASCII: the bash that macOS ships (3.2) reads other characters straight after
# a $VARIABLE as part of its name.
set -euo pipefail
cd "$(dirname "$0")"

STATICRYPT="staticrypt@3.5.4"          # the encryption tool, pinned
SRC="src/index.html"                   # the readable game (git-ignored)
LIST="src/passwords.json"              # the passwords people type (git-ignored)
OUT="index.html"                       # the encrypted page that GitHub Pages serves
TEMPLATE="lock-screen.html"            # the password screen
GATE="gate.js"                         # puts the password list into the lock screen
KEYCHAIN_SERVICE="kikkari-gate"        # the master key's name in the macOS Keychain
PREVIEW_PORT=8377
BRANCH="main"                          # the branch GitHub Pages serves

# The only files this repository may hold (the pre-commit hook has the same list).
ALLOWED="index.html .staticrypt.json .gitignore .nojekyll README.md release.sh gate.js lock-screen.html .githooks/pre-commit"

# Text that is in the readable game and must never be in what gets published.
markers() { printf '%s\n' 'id="tab-play"' 'numbers-round:v1' 'id="kkIntro"'; }

say() { printf '%s\n' "$*"; }
die() { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is not installed or not on the PATH."; }
ask() { local a=""; printf '%s' "$1"; read -r a || a=""; case "$a" in y|Y|yes|Yes|YES) return 0 ;; *) return 1 ;; esac; }

site_url() {
  local u; u=$(git remote get-url origin 2>/dev/null || true)
  printf '%s\n' "$u" | sed -E 's#^git@github\.com:#https://github.com/#; s#\.git$##; s#^https://github\.com/([^/]+)/([^/]+)/?$#https://\1.github.io/\2/#'
}

# --- the master key -----------------------------------------------------------------------------
# The page is encrypted under a long random key that nobody types. It lives in the macOS Keychain.
# The passwords people type are in src/passwords.json; each one unlocks the master key (see gate.js).

keychain_get() { security find-generic-password -a "$USER" -s "$KEYCHAIN_SERVICE" -w 2>/dev/null; }

new_master_key() {
  need node
  command -v security >/dev/null 2>&1 || die "The macOS Keychain ('security') is not available here."
  security add-generic-password -U -a "$USER" -s "$KEYCHAIN_SERVICE" -w "$(node -e 'process.stdout.write(require("crypto").randomBytes(32).toString("hex"))')" \
    || die "Could not save the master key to the Keychain."
}

load_master_key() {
  if [ -n "${STATICRYPT_PASSWORD:-}" ]; then
    :                                   # given in the environment (used by the tests)
  elif command -v security >/dev/null 2>&1; then
    if ! STATICRYPT_PASSWORD=$(keychain_get); then
      say "First run: making the master key and saving it in the Keychain as '$KEYCHAIN_SERVICE'."
      new_master_key
      STATICRYPT_PASSWORD=$(keychain_get) || die "The master key was saved but could not be read back from the Keychain."
    fi
  else
    die "No Keychain here. Set STATICRYPT_PASSWORD in the environment instead."
  fi
  [ "${#STATICRYPT_PASSWORD}" -ge 32 ] || die "The master key in the Keychain is too short. Run: bash release.sh rotate"
  export STATICRYPT_PASSWORD

  # The form of the key that opens the page (what a remembered device keeps), for gate.js.
  if [ ! -f .staticrypt.json ]; then npx --yes "$STATICRYPT" --salt >/dev/null || die "Could not create the salt (.staticrypt.json)."; fi
  KIKKARI_MASTER_HASH=$(npx --yes "$STATICRYPT" --share "" | sed -n 's/^#staticrypt_pwd=\([0-9a-f]\{64\}\)$/\1/p')
  [ -n "$KIKKARI_MASTER_HASH" ] || die "Could not work out the master key's hash."
  export KIKKARI_MASTER_HASH
}

# --- build and check ----------------------------------------------------------------------------

TMP=""
cleanup() { if [ -n "$TMP" ]; then rm -rf "$TMP"; fi; if [ -n "${SERVER:-}" ]; then kill "$SERVER" 2>/dev/null || true; fi; }
trap cleanup EXIT

check_encrypted() {   # refuse a page that is not encrypted, or that has readable game text in it
  local f="$1" m
  grep -qF 'staticryptInitiator' "$f" || die "$f is not an encrypted page."
  while IFS= read -r m; do
    if grep -qF -- "$m" "$f"; then die "Readable game text ($m) found in $f. Not publishing."; fi
  done <<EOF
$(markers)
EOF
}

build() {
  need node; need npx; need git
  [ -f "$SRC" ] || die "$SRC is missing. Put the readable game page there first."
  [ -f "$TEMPLATE" ] || die "$TEMPLATE is missing."
  [ -f "$GATE" ] || die "$GATE is missing."
  [ -f "$LIST" ] || die "$LIST is missing. It lists the passwords, like: { \"word\": {}, \"another\": { \"theme\": \"art deco\" } }"

  local m found=0
  while IFS= read -r m; do
    if grep -qF -- "$m" "$SRC"; then found=$((found + 1)); fi
  done <<EOF
$(markers)
EOF
  [ "$found" -gt 0 ] || die "$SRC has none of the texts this script looks for, so the leak check would prove nothing. Update markers() in release.sh."

  load_master_key
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/kikkari.XXXXXX")

  # Already built from this page, this lock screen, this list and this key? Then leave it alone
  # (each encryption comes out different, so rebuilding would make an empty-looking release).
  if [ -f "$OUT" ] && [ "$OUT" -nt "$SRC" ] && [ "$OUT" -nt "$TEMPLATE" ] && [ "$OUT" -nt "$GATE" ]; then
    npx --yes "$STATICRYPT" "$OUT" --decrypt -d "$TMP/cur" >/dev/null 2>&1 || true
    if [ -f "$TMP/cur/index.html" ] && cmp -s "$TMP/cur/index.html" "$SRC" && node "$GATE" check "$LIST" "$SRC" "$OUT" 2>/dev/null; then
      check_encrypted "$OUT"
      say "index.html is already the encrypted copy of $SRC with the current password list. Nothing to rebuild."
      return 0
    fi
  fi

  say "Encrypting ${SRC}..."
  node "$GATE" make "$LIST" "$SRC" "$TEMPLATE" "$TMP/lock-screen.html" || die "The password list could not be used."
  npx --yes "$STATICRYPT" "$SRC" -d "$TMP/enc" -t "$TMP/lock-screen.html" >/dev/null || die "The encryption tool failed."
  [ -f "$TMP/enc/index.html" ] || die "The encryption tool produced no page."

  # Check 1: it opens again with the master key, byte for byte.
  npx --yes "$STATICRYPT" "$TMP/enc/index.html" --decrypt -d "$TMP/dec" >/dev/null 2>&1 || true
  if ! { [ -f "$TMP/dec/index.html" ] && cmp -s "$TMP/dec/index.html" "$SRC"; }; then
    die "The encrypted page did not decrypt back to $SRC. Nothing was changed."
  fi
  # Check 2: nothing readable in it.
  check_encrypted "$TMP/enc/index.html"
  # Check 3: every password on the list opens it, with its theme, and nothing else is in there.
  node "$GATE" check "$LIST" "$SRC" "$TMP/enc/index.html" || die "The password list does not match the built page. Nothing was changed."

  cp "$TMP/enc/index.html" "$OUT"
  say "Built index.html: decrypts back to the page exactly, every password on the list opens it, and no readable game text in it."
}

# --- preview ------------------------------------------------------------------------------------

preview() {
  local url="http://localhost:$PREVIEW_PORT/"
  # (both loopback addresses, since "localhost" can mean either)
  node -e 'const http=require("http"),fs=require("fs"),f=process.argv[1],p=+process.argv[2];const h=function(q,s){s.writeHead(200,{"Content-Type":"text/html; charset=utf-8","Cache-Control":"no-store"});fs.createReadStream(f).pipe(s);};http.createServer(h).listen(p,"127.0.0.1");const v6=http.createServer(h);v6.on("error",function(){});v6.listen(p,"::1");' "$OUT" "$PREVIEW_PORT" &
  SERVER=$!
  disown "$SERVER" 2>/dev/null || true     # so the shell does not report it as 'Terminated' when it is stopped
  sleep 1
  if ! kill -0 "$SERVER" 2>/dev/null; then say "The preview could not start (is port $PREVIEW_PORT in use?). You can still publish, or stop here with Ctrl-C."; fi
  say "Preview of exactly what would be published: $url"
  if command -v open >/dev/null 2>&1; then open "$url" || true; fi
  local junk=""
  printf 'Press Enter when you have had a look... '; read -r junk || true
  kill "$SERVER" 2>/dev/null || true; SERVER=""
}

# --- publish ------------------------------------------------------------------------------------

publish() {
  local branch other f
  branch=$(git symbolic-ref --short HEAD 2>/dev/null || true)
  [ "$branch" = "$BRANCH" ] || die "Releases go out from '$BRANCH'; this folder is on '$branch'."

  chmod +x release.sh .githooks/pre-commit 2>/dev/null || true
  git config core.hooksPath .githooks          # so the pre-commit check runs on every commit here

  for f in $ALLOWED; do
    if [ -e "$f" ]; then git add -- "$f"; fi
  done

  printf '%s\n' $ALLOWED > "$TMP/allowed"
  other=$( { git ls-files; git diff --cached --name-only; } | sort -u | grep -vxF -f "$TMP/allowed" || true)
  [ -z "$other" ] || die "These are tracked or staged but not on the allowed list: $other"
  check_encrypted "$OUT"

  # What is there to send: something newly built, a release committed earlier that never went out, or both.
  local staged=1 unpushed=0 first=0
  if git diff --cached --quiet 2>/dev/null; then staged=0; fi
  if ! git rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null 2>&1; then
    first=1
    if git rev-parse -q --verify HEAD >/dev/null 2>&1; then unpushed=1; fi
  elif [ "$(git rev-list --count "refs/remotes/origin/$BRANCH..HEAD")" != 0 ]; then
    unpushed=1
  fi
  if [ "$staged" = 0 ] && [ "$unpushed" = 0 ]; then
    say "Nothing new to publish."
    return 0
  fi

  say ""
  say "About to publish to $(site_url):"
  if [ "$staged" = 1 ]; then git diff --cached --stat; fi
  if [ "$unpushed" = 1 ]; then say "(a release committed here earlier has not gone out yet: $(git log -1 --format=%s))"; fi
  if ! ask "Publish now? [y/N] "; then
    if [ "$staged" = 1 ]; then say "Not published. Nothing was committed or pushed."; else say "Not published. Nothing was pushed."; fi
    return 0
  fi
  if [ "$staged" = 1 ]; then git commit -q -m "Release $(date +%Y-%m-%d)"; fi
  git push -u origin "$BRANCH" || die "The push did not go through (git's own message is above). Nothing went out. The release is committed here, and the next 'bash release.sh' will send it."
  say ""
  say "Pushed. GitHub deploys it to $(site_url)"
  if [ "$first" = 1 ]; then
    say "First release: switch GitHub Pages on once. In the repository on GitHub:"
    say "  Settings > Pages > Build and deployment > Source: Deploy from a branch > branch '$BRANCH', folder '/(root)' > Save"
  fi
  say "If the site has not changed after a few minutes, the repository's Pages settings link to the deploy run."
}

# --- personal link ------------------------------------------------------------------------------

link() {
  need npx
  [ -f .staticrypt.json ] || die "Build once first: the link depends on this repository's salt (.staticrypt.json)."
  load_master_key
  say "Anyone with this link gets in without a password and stays in on that device. Send it with care:"
  npx --yes "$STATICRYPT" --share "$(site_url)" --share-remember
}

case "${1:-release}" in
  release)  build; preview; publish ;;
  build)    build ;;
  link)     link ;;
  rotate)   new_master_key; say "New master key saved. Now run: bash release.sh"; say "Once that release is out, every remembered device and every old link has to start again with a password." ;;
  *)        die "Unknown command '$1'. Use: bash release.sh [build | link | rotate]" ;;
esac
