#!/bin/sh
# install-sothis.sh — one-shot installer for the Sothis suite CLIs.
#
# NOTE — the Sothis suite now lives at github.com/Davidb3l/Sothis: install with
# `sothis install` (or the `sothis@sothis` plugin). This Sirius-hosted installer
# remains for compatibility and will be removed after two Sothis releases.
#
# Sothis is the local-first suite led by Sirius Forester: the foreman (`sirius`)
# claims work from an Ametrite board (`amt`), locks code through a Hayvenhurst
# code graph (`hayven`), pairs with Catryna Wikinelli (`catryna`) for the
# "why" docs, and rings PingMyBell (the desktop notch/voice app) when the fleet
# needs you. Each tool stands alone; full fleet control comes from all five.
#
# WHY this exists: the tools install five different ways. This script is the
# workhorse of "let's Sothis this up" — it installs the binaries the plugins
# can't ship, then finishes the Claude Code plugin half itself via the
# NON-interactive `claude plugin` CLI (v2.1.195+), and verifies the result:
#
#   sirius   — signed prebuilt binary  → this repo's install-sirius.sh (delegated)
#   hayven   — prebuilt binary         → Hayvenhurst's install-hayven.sh (delegated)
#   amt      — Rust binary (cargo)     → prebuilt release verified against pinned SHA256
#   catryna  — bun-based MCP plugin    → bun checked; the plugin comes from the
#                                        marketplace bundle (auto-installed below)
#
# Sirius and Hayvenhurst use their own installers. Ametrite is installed
# from a release archive matching the SHA256 in this plugin. When the
# Hayvenhurst plugin isn't already on disk, this fetches its install-hayven.sh
# over HTTPS from $HAYVEN_REPO at $HAYVEN_INSTALLER_REF (default: a release
# TAG, so the fetched script is an immutable, reviewed revision rather than
# whatever `main` holds today) and runs it. That fetched script then verifies
# the hayven binary's sha256 itself. Prefer the local copy (found
# automatically) or pass --skip-hayven and run /hayvenhurst:install-binary
# yourself if you'd rather not run a fetched script at all.
#
# Idempotent + safe to re-run: anything already on PATH is left alone. POSIX sh,
# covering macOS, Linux AND Windows under Git Bash / MSYS2 / Cygwin — nothing in
# this script's own preamble is OS-gated. Of the delegated installers, only
# install-sirius.sh handles the MINGW*/MSYS*/CYGWIN* uname (it pulls the
# windows-x64 asset and installs sirius.exe), and since v0.0.8 so does
# Hayvenhurst's install-hayven.sh (Windows support; install-hayven.ps1 for
# PowerShell). A hayven failure on Windows is still a WARNING with the manual
# route and the run carries on (anywhere else it stays fatal). PowerShell-only
# shells: use install-sothis.ps1.
#
# Usage:
#   install-sothis.sh                   # install every missing suite CLI
#   install-sothis.sh --check           # report presence of all five; never installs
#   install-sothis.sh --prefix DIR      # install binaries into DIR/bin (forwarded)
#   install-sothis.sh --require-signature  # forwarded to sirius; abort if unverifiable
#   install-sothis.sh --skip-hayven     # don't touch hayven (e.g. install it via its plugin)
#   install-sothis.sh --skip-amt        # skip amt installation
#   install-sothis.sh --skip-plugins    # never run `claude plugin ...` (report only)
#   install-sothis.sh --help
#
# Environment:
#   SOTHIS_INSTALL_PREFIX   override the install prefix (same as --prefix)
#   SOTHIS_SKIP_PLUGIN_INSTALL=1   same as --skip-plugins
#   HAYVEN_REPO             override hayven's owner/repo (default Davidb3l/Hayvenhurst-dev)
#   HAYVEN_INSTALLER_REF    ref for the fetched install-hayven.sh (default: a release tag)
#   AMETRITE_REPO           Ametrite release mirror (default Davidb3l/Ametrite)
#   Plus every variable the delegated installers honor (SIRIUS_REPO,
#   SIRIUS_RELEASE_TAG, SIRIUS_INSTALL_PREFIX, HAYVEN_INSTALL_PREFIX, …).
#   --prefix / SOTHIS_INSTALL_PREFIX override the per-tool *_INSTALL_PREFIX;
#   when neither is given, each tool's own default chain applies.

set -eu

PREFIX="${SOTHIS_INSTALL_PREFIX:-${CLAUDE_PLUGIN_DATA:-$HOME/.local}}"
# Whether the CALLER chose a prefix (flag or SOTHIS_INSTALL_PREFIX). Only then
# do we force --prefix onto the delegated installers; otherwise each tool's own
# default chain (TOOL_INSTALL_PREFIX > CLAUDE_PLUGIN_DATA > ~/.local) wins.
PREFIX_EXPLICIT=0
if [ -n "${SOTHIS_INSTALL_PREFIX:-}" ]; then PREFIX_EXPLICIT=1; fi
HAYVEN_REPO="${HAYVEN_REPO:-Davidb3l/Hayvenhurst-dev}"
# A TAG, not `main`: the fetched-over-HTTPS installer should be an immutable,
# reviewed revision. Bump deliberately when hayven ships installer changes.
HAYVEN_INSTALLER_REF="${HAYVEN_INSTALLER_REF:-v0.0.10}"
AMETRITE_REPO="${AMETRITE_REPO:-Davidb3l/Ametrite}"
MODE="install"
REQUIRE_SIG=0
SKIP_HAYVEN=0
SKIP_AMT=0

while [ $# -gt 0 ]; do
  case "$1" in
    --check) MODE="check" ;;
    --require-signature) REQUIRE_SIG=1 ;;
    --skip-hayven) SKIP_HAYVEN=1 ;;
    --skip-amt) SKIP_AMT=1 ;;
    --skip-plugins) SOTHIS_SKIP_PLUGIN_INSTALL=1 ;;
    --prefix)
      [ -n "${2:-}" ] || { echo "install-sothis: --prefix needs a directory" >&2; exit 2; }
      PREFIX="$2"; PREFIX_EXPLICIT=1; shift ;;
    --help|-h)
      # Print the whole header comment block, however long it grows (stops at
      # the first non-comment line) — no line-number to keep in sync.
      awk 'NR==1{next} /^#/{print; next} {exit}' "$0"
      exit 0
      ;;
    *) echo "install-sothis: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

BIN_DIR="$PREFIX/bin"
# Resolve this script's own directory so we can call its sibling install-sirius.sh
# regardless of the caller's cwd.
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

# Windows (Git Bash / MSYS2 / Cygwin). Nothing here refuses to run there — this
# only picks the right on-disk binary name and the right PATH advice.
IS_WINDOWS=0
EXE=""
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) IS_WINDOWS=1; EXE=".exe" ;;
esac

log()  { printf '%s\n' "$*" >&2; }
fail() { log "install-sothis: error: $*"; exit 1; }
have() {
  # macOS ships an unrelated /usr/sbin/amt. It is not the Ametrite CLI.
  command -v "$1" >/dev/null 2>&1 || return 1
  [ "$1" != amt ] || [ "$(command -v amt)" != /usr/sbin/amt ]
}

fetch() { # fetch <url> <dest>
  url="$1"; dest="$2"
  if have curl; then
    curl -fsSL "$url" -o "$dest"
  elif have wget; then
    wget -qO "$dest" "$url"
  else
    return 1
  fi
}

# A CLI counts as installed if it's on PATH or sitting in our install dir.
# $EXE is ".exe" on Windows, empty elsewhere, so the same call works on both.
tool_present() { # tool_present <bin>
  have "$1" || [ -x "$BIN_DIR/$1$EXE" ]
}

tool_where() { # tool_where <bin> -> human location on stdout
  if have "$1"; then command -v "$1"; elif [ -x "$BIN_DIR/$1$EXE" ]; then echo "$BIN_DIR/$1$EXE (not on PATH)"; else echo "not installed"; fi
}

# ---- the plugin half (the audited drop-off) ---------------------------------
# The CLIs and the Claude Code plugins install SEPARATELY, and a real machine
# audit (2026-08-05) found every binary present with the sirius plugin never
# installed — the printed /plugin handoff had silently dropped. So we CHECK the
# plugin half instead of only printing instructions.
#
# Detection: ~/.claude/plugins/known_marketplaces.json is keyed by marketplace
# name; installed_plugins.json v2 keys plugins as "<name>@<marketplace>". The
# same plugin can come from DIFFERENT marketplaces (hayvenhurst@hayvenhurst vs
# hayvenhurst@sirius-forester), so match the "<name>@ prefix, never a full key.
# Only the bundle marketplace is matched by its exact name — and EITHER the
# canonical `sothis` marketplace (Davidb3l/Sothis) or the legacy
# `sirius-forester` one (Davidb3l/Sirius-Forester) satisfies it, for the whole
# two-release compatibility window.
CLAUDE_PLUGINS_DIR="${CLAUDE_PLUGINS_DIR:-$HOME/.claude/plugins}"

plugin_handoff_missing() { # -> " item," list on stdout; empty = complete
  pm_missing=""
  grep -Eqs '"(sothis|sirius-forester)"' "$CLAUDE_PLUGINS_DIR/known_marketplaces.json" \
    || pm_missing="$pm_missing bundle-marketplace,"
  for p in sirius hayvenhurst catryna; do
    grep -qs "\"$p@" "$CLAUDE_PLUGINS_DIR/installed_plugins.json" \
      || pm_missing="$pm_missing $p-plugin,"
  done
  printf '%s' "${pm_missing%,}"
}

# Catryna is a PLUGIN. It may come from the canonical Sothis marketplace
# (catryna@sothis), the legacy Sirius-hosted bundle (catryna@sirius-forester) or
# its standalone marketplace (catryna@catryna-wikinelli) — accept any.
catryna_plugin_installed() {
  grep -Eqs '"catryna@(sothis|sirius-forester|catryna-wikinelli)"' \
    "$CLAUDE_PLUGINS_DIR/installed_plugins.json"
}

# ---- the SSH-clone trap ------------------------------------------------------
# Observed on a real Windows box (2026-08-24): `claude plugin install` clones a
# git-subdir plugin source over SSH. On an HTTPS-only machine that fails first
# with "No ED25519 host key is known" (strict host checking) and then, once host
# keys exist, with "Permission denied (publickey)". Note the asymmetry:
# `claude plugin marketplace add` DOES fall back to HTTPS, `plugin install` does
# NOT — and this bundle's .claude-plugin/marketplace.json declares hayvenhurst
# with "source": "git-subdir", exactly the plugin type that fails.
#
# This used to be swallowed by `>/dev/null 2>&1`, leaving the user with a bare
# YOU ARE NOT DONE block, no cause and no fix. So: capture, surface, and when it
# smells like SSH, print the verified workaround as a ready-to-paste command.
SSH_FAILURE_SEEN=0

plugin_out_is_ssh_failure() { # plugin_out_is_ssh_failure <captured output>
  printf '%s\n' "$1" | grep -Eq \
    'Permission denied \(publickey\)|host key is known|Host key verification failed|ssh: connect|git@github\.com'
}

log_indented() { # log_indented <captured output>
  [ -n "$1" ] || return 0
  printf '%s\n' "$1" | sed 's/^/      /' >&2
}

# The verified workaround: an env-scoped URL rewrite. It lives only in the
# environment of the one command, so the user's git config is never touched.
print_ssh_workaround() { # print_ssh_workaround <command to re-run>
  SSH_FAILURE_SEEN=1
  log ""
  log "  ^ that is the SSH-clone failure: 'claude plugin install' clones"
  log "    git-subdir plugin sources over SSH, and this machine has no usable"
  log "    GitHub SSH key. ('claude plugin marketplace add' falls back to HTTPS;"
  log "    'plugin install' does not.) Re-run it with an env-scoped rewrite that"
  log "    sends git over HTTPS instead — copy-paste this whole thing:"
  log ""
  log "      GIT_CONFIG_COUNT=1 \\"
  log "      GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf \\"
  log "      GIT_CONFIG_VALUE_0=git@github.com: \\"
  log "      $1"
  log ""
  log "    It is scoped to that one command; nothing in your git config changes."
}

# Auto-install the plugin half when possible. Claude Code v2.1.195+ ships a
# NON-interactive `claude plugin` CLI, so this script can finish the handoff
# itself instead of printing homework. Guarded three ways: the kill-switch
# (--skip-plugins / SOTHIS_SKIP_PLUGIN_INSTALL=1 — tests use the env so
# fixture runs never mutate real plugin state), a missing `claude` CLI (fall
# through to the printed instructions), and per-command || fallbacks (an older
# claude that prompts interactively just fails fast under </dev/null and the
# block below picks up whatever is still missing).
attempt_plugin_autoinstall() {
  [ "${SOTHIS_SKIP_PLUGIN_INSTALL:-0}" = "1" ] && return 0
  have claude || return 0
  ph="$(plugin_handoff_missing)"
  [ -z "$ph" ] && return 0
  log ""
  log "install-sothis: finishing the plugin half via the claude CLI (non-interactive)"
  # Which marketplace the plugin installs come from: the canonical `sothis` one
  # (Davidb3l/Sothis) when it is already added, else the legacy Sirius-hosted
  # one — the one that is published today (two-release compatibility window).
  pm="sirius-forester"
  if grep -qs '"sothis"' "$CLAUDE_PLUGINS_DIR/known_marketplaces.json"; then pm="sothis"; fi
  case "$ph" in *bundle-marketplace*)
    # stdin stays redirected from /dev/null so a prompting CLI can never block;
    # 2>&1 into the capture so the reason survives instead of going to /dev/null.
    if mp_out="$(claude plugin marketplace add Davidb3l/Sirius-Forester </dev/null 2>&1)"; then
      log "  added marketplace: sirius-forester"
    else
      log "  marketplace add failed (claude CLI too old? needs v2.1.195+) — it said:"
      log_indented "$mp_out"
      if plugin_out_is_ssh_failure "$mp_out"; then
        print_ssh_workaround "claude plugin marketplace add Davidb3l/Sirius-Forester"
      fi
      log "  (routes to finish it by hand are in the block below)"
    fi ;;
  esac
  for p in sirius hayvenhurst catryna; do
    case "$ph" in *" $p-plugin"*|"$p-plugin"*)
      if pi_out="$(claude plugin install "$p@$pm" </dev/null 2>&1)"; then
        log "  installed plugin: $p@$pm"
      else
        log "  $p plugin install failed — it said:"
        log_indented "$pi_out"
        if plugin_out_is_ssh_failure "$pi_out"; then
          print_ssh_workaround "claude plugin install $p@$pm"
        else
          log "  (routes to finish it by hand are in the block below)"
        fi
      fi ;;
    esac
  done
}

# The loud finish. A printed list buried in install output is a drop-off point;
# this block is unmissable and names ONLY what is actually missing.
#
# Deliberate asymmetry rule (mirrors doctor's plugin_handoff intent): a box
# with NO ~/.claude at all is not a Claude Code machine — yelling YOU ARE NOT
# DONE about /plugin commands there is a false alarm, so we print one quiet
# note instead. But ~/.claude PRESENT with no plugins state is exactly the
# cold-start Claude Code user this block exists for — full volume.
print_plugin_handoff_block() {
  if [ ! -d "$HOME/.claude" ] && [ ! -d "$CLAUDE_PLUGINS_DIR" ]; then
    log ""
    log "install-sothis: no Claude Code detected on this machine — skipping the"
    log "  plugin-half check. If you use Claude Code elsewhere, finish there with:"
    log "  claude plugin marketplace add Davidb3l/Sothis"
    return 0
  fi
  ph="$(plugin_handoff_missing)"
  if [ -z "$ph" ]; then
    log ""
    log "install-sothis: plugin half complete — bundle marketplace + plugins present."
    return 0
  fi
  log ""
  log "============================================================================"
  log "  YOU ARE NOT DONE."
  log "  The CLIs are installed, but the Claude Code PLUGIN half is missing:$ph"
  log ""
  log "  Any ONE of these routes finishes it:"
  log ""
  log "  a) From any shell (claude CLI v2.1.195+) — the canonical Sothis marketplace:"
  case "$ph" in *bundle-marketplace*) log "       claude plugin marketplace add Davidb3l/Sothis" ;; esac
  case "$ph" in *" sirius-plugin"*|"sirius-plugin"*) log "       claude plugin install sirius@sothis" ;; esac
  case "$ph" in *hayvenhurst-plugin*) log "       claude plugin install hayvenhurst@sothis" ;; esac
  case "$ph" in *catryna-plugin*)     log "       claude plugin install catryna@sothis" ;; esac
  log "     (The old Sirius-hosted marketplace — Davidb3l/Sirius-Forester, plugins"
  log "      @sirius-forester — still works during the compatibility window and"
  log "      satisfies this check too.)"
  if [ "$SSH_FAILURE_SEEN" = "1" ]; then
    log ""
    log "     This machine hit the SSH-clone failure above, so those commands need"
    log "     the HTTPS rewrite in front of them, e.g. on one line:"
    log "       GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf GIT_CONFIG_VALUE_0=git@github.com: claude plugin install hayvenhurst@sothis"
  fi
  log ""
  log "  b) Claude DESKTOP APP (no terminal): click + next to the prompt box"
  log "     -> Plugins -> Add plugin -> add the Davidb3l/Sothis"
  log "     marketplace and install what's listed above."
  log ""
  log "  c) Terminal claude session: the interactive /plugin dialog."
  log ""
  log "  Plugins are per-machine — one route, any surface, done everywhere."
  log "  Then confirm with:  sirius doctor"
  log "============================================================================"
}

# ---- --check: report all five, install nothing -----------------------------

# PingMyBell is a desktop app, not a PATH CLI: count it installed if the app
# bundle exists (macOS) or a `pingmybell` binary is reachable.
pingmybell_where() {
  if [ -d "/Applications/PingMyBell.app" ]; then echo "/Applications/PingMyBell.app"
  elif have pingmybell; then command -v pingmybell
  else echo "not installed"; fi
}

if [ "$MODE" = "check" ]; then
  log "Sothis suite status:"
  for t in sirius hayven amt; do
    log "  $t: $(tool_where "$t")"
  done
  # catryna is a Claude Code PLUGIN, not a PATH binary — a PATH lookup always
  # said "not installed" (SOT-26). Report the plugin, and its runtime (bun).
  if catryna_plugin_installed; then
    log "  catryna (plugin): installed"
  else
    log "  catryna (plugin): not installed"
  fi
  have bun && log "  bun (catryna runtime): $(command -v bun)" || log "  bun (catryna runtime): not installed"
  # pingmybell is a desktop app; report the bundle.
  log "  pingmybell (the bell): $(pingmybell_where)"
  # The plugin half — the audited drop-off. Report it here too so a --check
  # is a complete picture, not just the CLI half.
  ph="$(plugin_handoff_missing)"
  if [ -n "$ph" ]; then
    log "  claude code plugin half: MISSING —$ph"
  else
    log "  claude code plugin half: complete"
  fi
  # Exit 0 if the foreman + graph are present, 3 otherwise (mirrors the per-tool
  # --check contract so a SessionStart hook can branch on it).
  if tool_present sirius && tool_present hayven; then exit 0; fi
  exit 3
fi

# ---- sirius (delegated to the bundled installer) ---------------------------
install_sirius() {
  if tool_present sirius; then
    log "sirius: already installed ($(tool_where sirius)); skipping."
    return 0
  fi
  installer="$SCRIPT_DIR/install-sirius.sh"
  [ -f "$installer" ] || fail "cannot find install-sirius.sh next to this script ($installer)"
  log "sirius: installing via install-sirius.sh"
  set --
  # Force our prefix only when the caller chose one; otherwise let the tool's
  # own default chain (SIRIUS_INSTALL_PREFIX > CLAUDE_PLUGIN_DATA > ~/.local)
  # decide, as the header promises.
  [ "$PREFIX_EXPLICIT" = "1" ] && set -- --prefix "$PREFIX"
  [ "$REQUIRE_SIG" = "1" ] && set -- "$@" --require-signature
  sh "$installer" "$@" || fail "install-sirius.sh failed"
}

# ---- hayven (delegated to Hayvenhurst's own installer) ----------------------
# Prefer a copy already on disk (installed Hayvenhurst plugin); fall back to
# fetching it over HTTPS from the pinned repo. Either way, hayven's script does
# its own download + checksum verification.
#
# Layouts differ by install path:
#   marketplaces/hayvenhurst/            = a clone of Hayvenhurst-dev, so the
#                                          script sits under plugin/scripts/.
#   cache/<marketplace>/hayvenhurst/<v>/ = the INSTALLED PLUGIN root (no
#                                          plugin/ segment), so scripts/ is
#                                          top-level. <marketplace> is
#                                          `hayvenhurst` for a standalone
#                                          install and `sirius-forester` for
#                                          the Sothis bundle; accept any.
find_local_hayven_installer() {
  for cand in \
    "$HOME/.claude/plugins/marketplaces/hayvenhurst/plugin/scripts/install-hayven.sh" \
    "$HOME/.claude/plugins/cache"/*/hayvenhurst/*/scripts/install-hayven.sh ; do
    [ -f "$cand" ] && { printf '%s\n' "$cand"; return 0; }
  done
  return 1
}

# On Windows a hayven failure is a WARNING, not an abort: a `fail` here would
# take amt / catryna / sirius doctor / the plugin half down with it. Say what
# happened, how to get hayven by hand, and carry on. On macOS/Linux a failure
# is a real failure: still fatal.
#
# Hayvenhurst v0.0.8+ ships Windows-capable installers (install-hayven.sh under
# Git Bash/MSYS/Cygwin and install-hayven.ps1 for PowerShell); an OLDER pinned
# ref (v0.0.6 and earlier) refused MINGW*/MSYS*/CYGWIN* as an "unsupported OS".
hayven_failed() { # hayven_failed <reason>
  [ "$IS_WINDOWS" = "1" ] || fail "$1"
  log ""
  log "hayven: WARNING: $1"
  log "        Skipping hayven and carrying on with the rest of the suite."
  log "        Hayvenhurst v0.0.8+ has Windows installers (install-hayven.sh /"
  log "        install-hayven.ps1) — if this ran an older HAYVEN_INSTALLER_REF it"
  log "        may have refused this shell. Either way, install hayven by hand: from"
  log "          https://github.com/$HAYVEN_REPO/releases/latest"
  log "        take hayvenhurst-<version>-windows-x64.tar.gz, check it against the"
  log "        .sha256 published beside it, extract it (tar -xzf), and put hayven.exe"
  log "        (plus hayven-native.exe if present) in $BIN_DIR"
  log "        Until then sirius still runs, with reduced function: no Hayvenhurst"
  log "        code graph (locks, maps, impact), and sirius doctor will flag hayven."
}

install_hayven() {
  if [ "$SKIP_HAYVEN" = "1" ]; then
    log "hayven: --skip-hayven set; skipping."
    return 0
  fi
  if tool_present hayven; then
    log "hayven: already installed ($(tool_where hayven)); skipping."
    return 0
  fi
  if local_installer="$(find_local_hayven_installer)"; then
    log "hayven: installing via local install-hayven.sh ($local_installer)"
    set --
    [ "$PREFIX_EXPLICIT" = "1" ] && set -- --prefix "$PREFIX"
    # Same interrupt rule as the fetched path below: Ctrl-C must STOP the run.
    # hayven's own installer traps INT for cleanup and then exits normally, so
    # bash would otherwise see an ordinary failure and carry on (on Windows,
    # into the warn-and-continue path and on to plugin installs).
    hayven_rc=0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    sh "$local_installer" "$@" || hayven_rc=$?
    trap - INT TERM
    if [ "$hayven_rc" -gt 128 ]; then
      fail "install-hayven.sh was interrupted (exit $hayven_rc) — stopping"
    fi
    [ "$hayven_rc" = "0" ] || hayven_failed "install-hayven.sh failed (exit $hayven_rc)"
    return 0
  fi
  url="https://raw.githubusercontent.com/$HAYVEN_REPO/$HAYVEN_INSTALLER_REF/plugin/scripts/install-hayven.sh"
  log "hayven: no local installer found; fetching $url"
  tmp="$(mktemp "${TMPDIR:-/tmp}/install-hayven.XXXXXX")" || fail "mktemp failed"
  # shellcheck disable=SC2064
  trap "rm -f \"$tmp\"" EXIT
  # An interrupt must STOP the run, not fall through to the Windows
  # warn-and-carry-on path below (which would go on to change plugin state the
  # user just asked us not to touch). A bare cleanup trap would run and return.
  # shellcheck disable=SC2064
  trap "rm -f \"$tmp\"; exit 130" INT
  # shellcheck disable=SC2064
  trap "rm -f \"$tmp\"; exit 143" TERM
  # Every exit below cleans up $tmp and drops the trap itself: on Windows
  # hayven_failed RETURNS (the run carries on), so the EXIT trap alone would
  # leave the temp file around until the very end — and then fire on a stale
  # path. On other platforms hayven_failed exits, and the cleanup has already run.
  if ! fetch "$url" "$tmp"; then
    rm -f "$tmp"; trap - EXIT INT TERM
    hayven_failed "could not download install-hayven.sh from $HAYVEN_REPO@$HAYVEN_INSTALLER_REF
        (need curl or wget). Install hayven yourself with /hayvenhurst:install-binary,
        or re-run with --skip-hayven."
    return 0
  fi
  if [ ! -s "$tmp" ]; then
    rm -f "$tmp"; trap - EXIT INT TERM
    hayven_failed "downloaded install-hayven.sh was empty"
    return 0
  fi
  set --
  [ "$PREFIX_EXPLICIT" = "1" ] && set -- --prefix "$PREFIX"
  hayven_rc=0
  sh "$tmp" "$@" || hayven_rc=$?
  rm -f "$tmp"
  trap - EXIT INT TERM
  # Killed by a signal (exit > 128, e.g. 130 for Ctrl-C reaching only the
  # child): an interrupted install, never an "unsupported OS" to shrug off.
  if [ "$hayven_rc" -gt 128 ]; then
    fail "install-hayven.sh was interrupted (exit $hayven_rc) — stopping"
  fi
  [ "$hayven_rc" = "0" ] || hayven_failed "install-hayven.sh failed (exit $hayven_rc)"
}

# The suite plugin pins the release and the digest of each supported archive.
# Extract in the target directory so the final rename stays on one filesystem.
install_amt() (
  if [ "$SKIP_AMT" = "1" ]; then
    log "amt: --skip-amt set; skipping."
    return 0
  fi
  if tool_present amt; then
    log "amt: already installed ($(tool_where amt))."
    existing="$BIN_DIR/amt$EXE"
    if have amt; then existing="$(command -v amt)"; fi
    if ! "$existing" review --help >/dev/null 2>&1; then
      log "amt: upgrade to 0.5.5 or later for saved views and the review queue."
    fi
    return 0
  fi
  case "$(uname -s)-$(uname -m)" in
    Darwin-arm64|Darwin-aarch64) asset=amt-aarch64-apple-darwin.tar.xz ;;
    Darwin-x86_64) asset=amt-x86_64-apple-darwin.tar.xz ;;
    Linux-arm64|Linux-aarch64) asset=amt-aarch64-unknown-linux-gnu.tar.xz ;;
    Linux-x86_64) asset=amt-x86_64-unknown-linux-gnu.tar.xz ;;
    MINGW*|MSYS*|CYGWIN*) asset=amt-x86_64-pc-windows-msvc.zip ;;
    *) fail "amt: unsupported platform. Install from source or pass --skip-amt." ;;
  esac
  version=0.5.5
  expected="$(awk -v asset="$asset" '$2 == asset {print $1}' "$SCRIPT_DIR/amt-$version.sha256")"
  [ "${#expected}" = 64 ] || fail "amt: missing checksum for $asset"
  mkdir -p "$BIN_DIR"
  stage="$(mktemp -d "$BIN_DIR/.amt.XXXXXXXX")" || fail "amt: cannot stage download"
  trap 'rm -rf "$stage"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  log "amt: installing $version ($asset)"
  fetch "https://github.com/$AMETRITE_REPO/releases/download/v$version/$asset" "$stage/$asset" ||
    fail "amt: download failed. Check your connection or pass --skip-amt."
  if have sha256sum; then digest="$(sha256sum < "$stage/$asset")"
  elif have shasum; then digest="$(shasum -a 256 < "$stage/$asset")"
  else fail "amt: need sha256sum or shasum"; fi
  [ "${digest%% *}" = "$expected" ] || fail "amt: checksum mismatch for $asset"
  case "$asset" in
    *.zip)
      if have unzip; then
        unzip -q "$stage/$asset" amt.exe -d "$stage"
      elif have powershell.exe && have cygpath; then
        # Git for Windows can omit unzip. Keep user paths out of PowerShell source.
        AMT_STAGE="$(cygpath -aw "$stage")" AMT_ARCHIVE="$(cygpath -aw "$stage/$asset")" \
          powershell.exe -NoProfile -NonInteractive -Command \
          '$ErrorActionPreference = "Stop"; Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::ExtractToDirectory($env:AMT_ARCHIVE, $env:AMT_STAGE)'
      else
        fail "amt: need unzip or Windows PowerShell with cygpath to extract $asset"
      fi ;;
    *) tar -xJf "$stage/$asset" -C "$stage" --strip-components 1 ;;
  esac
  exe="$stage/amt$EXE"
  chmod +x "$exe"
  [ "$("$exe" --version)" = "amt $version" ] || fail "amt: unexpected binary version"
  "$exe" review --help >/dev/null || fail "amt: review workflow unavailable"
  target="$BIN_DIR/amt$EXE"
  if [ -e "$target" ] || [ -L "$target" ]; then fail "amt: refusing to replace $target"; fi
  mv "$exe" "$target"
  log "amt: installed $version. With Bun, run \"$target\" serve and open http://localhost:1776."
)

# ---- catryna (a plugin; verify its bun runtime) ----------------------------
check_catryna() {
  # Catryna may come from the canonical Sothis marketplace (catryna@sothis), the
  # legacy Sirius-hosted bundle (catryna@sirius-forester) or its standalone
  # marketplace (catryna@catryna-wikinelli) — catryna_plugin_installed accepts any.
  if catryna_plugin_installed; then
    log "catryna: plugin installed."
  else
    log ""
    log "catryna (Catryna Wikinelli, the docs): plugin not installed — the"
    log "  auto-install step at the end of this run will try to fix that."
  fi
  if ! have bun; then
    log "catryna: WARNING: bun not found. The Catryna MCP server runs on bun;"
    log "         install it: https://bun.sh  (curl -fsSL https://bun.sh/install | bash)"
  fi
}

# ---- pingmybell (desktop app; detect only, never auto-install) --------------
check_pingmybell() {
  case "$(pingmybell_where)" in
    "not installed")
      log ""
      log "pingmybell (the bell, optional): not installed. Voice callouts + a notch"
      log "command center for the fleet — a desktop app, built from source (early"
      log "alpha, macOS; no prebuilt releases yet):"
      log "  https://github.com/Davidb3l/pingmybell"
      ;;
    *) log "pingmybell: installed ($(pingmybell_where))." ;;
  esac
}

# ---- run --------------------------------------------------------------------
log "install-sothis: installing the Sothis suite CLIs (prefix: $PREFIX)"
log ""
install_sirius
install_hayven
install_amt
check_catryna
check_pingmybell

# PATH hint if our install dir isn't on PATH. On Windows this is the common
# case — ~/.local/bin is a Unix convention nothing on Windows adds — so print
# the permanent fix too. We never mutate the user's PATH from this script.
case ":$PATH:" in
  *":$BIN_DIR:"*) : ;;
  *)
    log ""
    log "note: $BIN_DIR is not on your PATH."
    if [ "$IS_WINDOWS" = "1" ]; then
      log ""
      log "  This shell only (Git Bash):"
      log "      export PATH=\"$BIN_DIR:\$PATH\"   # add to ~/.bashrc to persist it here"
      log ""
      log "  Permanently, for ALL of Windows (PowerShell, cmd, editors, Claude Code)"
      log "  — run this ONCE in PowerShell, then close and reopen your shells:"
      log ""
      # Raw registry write, keeping Path's REG_EXPAND_SZ kind: the old
      # [Environment]::SetEnvironmentVariable one-liner flattened it to REG_SZ,
      # freezing every %VAR% entry. The dummy-variable delete broadcasts it.
      log '      $d="$env:USERPROFILE\.local\bin"; $k=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Environment"); $p=[string]$k.GetValue("Path","",[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames); $k.SetValue("Path",($p.TrimEnd(";")+";"+$d).TrimStart(";"),[Microsoft.Win32.RegistryValueKind]::ExpandString); $k.Close(); [Environment]::SetEnvironmentVariable("SIRIUS_PATH_BROADCAST",$null,"User")'
      log ""
      log "  That command appends the DEFAULT prefix (%USERPROFILE%\\.local\\bin)."
      log "  You installed into: $BIN_DIR"
      log "  If those differ, substitute the Windows form of the path above."
      log "  Already-running shells, editors and apps must be RESTARTED to see it."
    else
      log "      export PATH=\"$BIN_DIR:\$PATH\"   # add to ~/.zshrc or ~/.bashrc"
    fi
    ;;
esac

log ""
log "install-sothis: CLI half done."

# The foreman's health check — the suite's ground truth. It needs a .sirius/
# workspace; if there isn't one yet, point at `sirius init` instead of letting
# doctor error out.
if tool_present sirius; then
  SIRIUS_BIN="sirius"
  have sirius || SIRIUS_BIN="$BIN_DIR/sirius$EXE"
  if [ -d .sirius ]; then
    log "install-sothis: running sirius doctor"
    "$SIRIUS_BIN" doctor || true
  else
    log "Next: in your repo, run  sirius init  then  sirius doctor"
  fi
fi

# Finish the plugin half ourselves when the claude CLI allows it, then verify.
# LAST output on purpose: if anything is STILL missing after the attempt, this
# is an unmissable YOU ARE NOT DONE block.
attempt_plugin_autoinstall
print_plugin_handoff_block
