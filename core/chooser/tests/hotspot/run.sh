#!/usr/bin/env bash
# run.sh <Hotspot.java> <HotspotService.java> <HotspotReceiver.java> <AndroidManifest.xml> <ProfileActivity.java>
# (NWP-20261028-08; the ProfileActivity pins are NWP-20261028-11)
# Compiles Hotspot.java against HotspotCases and runs it, then pins the glue and the manifest as data.
# Exit: 0 pass, 1 a case or pin failed (the only code that convicts a mutant), 2 a file is missing, 3 compile failure.
set -uo pipefail
HS="${1:-}"; SV="${2:-}"; RC="${3:-}"; MF="${4:-}"; PA="${5:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
for f in "$HS" "$SV" "$RC" "$MF" "$PA" "$HERE/HotspotCases.java"; do
  [ -f "$f" ] || { echo "FAIL: missing ${f:-<unset>}" >&2; exit 2; }
done
if [ -z "${W:-}" ]; then W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT; fi
: "${JAVAC:=javac}" "${JAVA:=java}"
D=$(mktemp -d -p "$W") || exit 2
mkdir -p "$D/src/com/nowhere/chooser" "$D/out"
cp "$HS" "$D/src/com/nowhere/chooser/Hotspot.java"
cp "$HERE/HotspotCases.java" "$D/src/com/nowhere/chooser/HotspotCases.java"
"$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$D/out" "$D"/src/com/nowhere/chooser/*.java || exit 3
"$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$D/out" com.nowhere.chooser.HotspotCases
rc=$?
if [ "$rc" -ne 0 ]; then [ "$rc" -eq 1 ] && exit 1 || exit 3; fi

fail=0
pin() { # pin <ok 0/1> <what>
  if [ "$1" -eq 0 ]; then echo "  pin ok: $2"; else echo "--- FAIL: pin: $2"; fail=1; fi
}
count() { grep -cF -- "$2" "$1" || true; }

# 1. the pure file stays pure
pin "$([ "$(grep -c android "$HS" || true)" -eq 0 ] && echo 0 || echo 1)" "Hotspot.java names nothing from the platform"
# 2/3. manifest
for p in TETHER_PRIVILEGED NETWORK_SETTINGS; do
  pin "$([ "$(count "$MF" "android.permission.$p")" -eq 1 ] && [ "$(count "$MF" "<uses-permission android:name=\"android.permission.$p\"/>")" -eq 1 ] && echo 0 || echo 1)" "$p declared once"
done
for c in "service:HotspotService" "receiver:HotspotReceiver"; do
  k="${c%%:*}"; n="${c##*:}"
  pin "$([ "$(count "$MF" "\".$n\"")" -eq 1 ] && [ "$(count "$MF" "<$k android:name=\".$n\" android:exported=\"false\"/>")" -eq 1 ] && echo 0 || echo 1)" "$n declared once, not exported, no intent-filter"
done
# 4/5. START's order: the check before any framework call, the owner before the start
body=$(awk '/private String start\(/{on=1} on{print} on&&/^    }$/{exit}' "$SV")
pin "$([ -n "$body" ] && echo 0 || echo 1)" "HotspotService.start( found"
chk=$(printf '%s\n' "$body" | grep -n 'Hotspot.mayStart(' | head -1 | cut -d: -f1)
fw=$(printf '%s\n' "$body" | grep -nE 'wifi\(|tether\(|wifi\.|tether\.|getSystemService|setSoftApConfiguration\(|startTethering\(' | head -1 | cut -d: -f1)
pin "$([ -n "$chk" ] && [ -n "$fw" ] && [ "$chk" -lt "$fw" ] && echo 0 || echo 1)" "mayStart comes before any WifiManager/TetheringManager call in START"
lk=$(printf '%s\n' "$body" | grep -n 'synchronized (LOCK)' | head -1 | cut -d: -f1)
pin "$([ -n "$chk" ] && [ -n "$lk" ] && [ "$lk" -lt "$chk" ] && grep -q 'ActivityManager.getCurrentUser()' <<<"$(grep 'Hotspot.mayStart(' <<<"$body")" && echo 0 || echo 1)" "START reads the foreground and checks mayStart INSIDE the lock the release takes (a queued start sees the session gone)"
pin "$(grep -q 'R_CALLER' <<<"$(grep -A1 'Hotspot.mayStart(' <<<"$body")" && echo 0 || echo 1)" "a refused start answers ERR-HS caller"
own=$(printf '%s\n' "$body" | grep -n '^ *owner = callerUser;$' | cut -d: -f1)
st=$(printf '%s\n' "$body" | grep -n 'startTethering(' | cut -d: -f1)
pin "$([ "$(printf '%s\n' "$own" | grep -c .)" -eq 1 ] && [ "$(printf '%s\n' "$st" | grep -c .)" -eq 1 ] && [ "$own" -lt "$st" ] && echo 0 || echo 1)" "the owner is assigned before startTethering"
pin "$([ "$(count "$SV" 'writeNoException')" -eq 0 ] && [ "$(count "$SV" 'reply.writeString(line)')" -eq 1 ] && echo 0 || echo 1)" "the reply is the bare string: no exception header"
# 6. identity
pin "$([ "$(count "$SV" 'UserHandle.myUserId() != 0')" -ge 1 ] && [ "$(count "$SV" 'Binder.getCallingUid()')" -ge 1 ] && [ "$(count "$SV" 'ActivityManager.getCurrentUser()')" -ge 1 ] && echo 0 || echo 1)" "service checks user 0, the calling uid and the foreground user"
# 7. receiver
rs=$(grep -n 'Hotspot.resetSsid(' "$RC" | head -1 | cut -d: -f1)
rp=$(grep -n 'Hotspot.resetPassphrase(' "$RC" | head -1 | cut -d: -f1)
sa=$(grep -n 'setSoftApConfiguration(' "$RC" | head -1 | cut -d: -f1)
pin "$([ -n "$rs" ] && [ -n "$rp" ] && [ -n "$sa" ] && [ "$sa" -gt "$rs" ] && [ "$sa" -gt "$rp" ] && [ "$(count "$RC" 'new java.security.SecureRandom()')" -ge 1 ] && echo 0 || echo 1)" "receiver sets a SecureRandom reset configuration"
pin "$([ "$(count "$RC" 'goAsync()')" -ge 1 ] && [ "$(count "$RC" '.finish()')" -ge 1 ] && [ "$(count "$RC" 'UserHandle.myUserId() != 0')" -ge 1 ] && echo 0 || echo 1)" "receiver is user 0 only and finishes its async result"
# 8. nothing logs, toasts or replies a name or passphrase
for f in "$SV" "$RC"; do
  logs=$(grep -n 'Log\.' "$f" || true)
  badlog=$(printf '%s\n' "$logs" | grep -iE 'ssid|pass' || true)
  incomplete=$(printf '%s\n' "$logs" | grep -v ');' | grep . || true)
  pin "$([ -z "$badlog" ] && [ -z "$incomplete" ] && echo 0 || echo 1)" "$(basename "$f"): no Log line names the ssid or passphrase"
  pin "$([ "$(grep -c Toast "$f" || true)" -eq 0 ] && echo 0 || echo 1)" "$(basename "$f"): no Toast"
done

# 9. the session's screen (NWP-20261028-11). Regions are cut by their markers/signatures, so another slice's edit of
# ProfileActivity elsewhere cannot move them.
region=$(awk '/NWP-20261028-11: Hotspot & tethering\./{on=1} on{print} /---- end NWP-20261028-11/{exit}' "$PA")
pin "$([ -n "$region" ] && echo 0 || echo 1)" "ProfileActivity: the Hotspot & tethering region found"
# the Preferences row is offered only through Hotspot.offered(sessionType, offlineSession), directly above its add
pin "$([ "$(count "$PA" 'rows.add("Hotspot & tethering");')" -eq 1 ] && grep -qF 'if (Hotspot.offered(sessionType, offlineSession)) {' <<<"$(grep -B1 'rows.add("Hotspot & tethering");' "$PA" | head -1)" && echo 0 || echo 1)" "the Preferences row is offered only through Hotspot.offered(sessionType, offlineSession)"
# the row sits after Mobile data and before Location services
mdl=$(grep -n 'rows.add("Mobile data");' "$PA" | head -1 | cut -d: -f1)
hsl=$(grep -n 'rows.add("Hotspot & tethering");' "$PA" | head -1 | cut -d: -f1)
ll=$(grep -n 'rows.add("Location services");' "$PA" | head -1 | cut -d: -f1)
pin "$([ -n "$mdl" ] && [ -n "$hsl" ] && [ -n "$ll" ] && [ "$mdl" -lt "$hsl" ] && [ "$hsl" -lt "$ll" ] && echo 0 || echo 1)" "the row is after Mobile data and before Location services"
# the saved config: one sibling file, read with parseConfig, written with configText through writeAtomic
pin "$([ "$(count "$PA" 'static final String HOTSPOT_FILE = "nowhere-hotspot";')" -eq 1 ] && echo 0 || echo 1)" "HOTSPOT_FILE is the sibling file nowhere-hotspot"
rd=$(awk '/private String\[\] savedHotspot\(\)/{on=1} on{print} on&&/^    }$/{exit}' "$PA")
pin "$(grep -q 'HOTSPOT_FILE' <<<"$rd" && grep -q 'Hotspot.parseConfig(' <<<"$rd" && echo 0 || echo 1)" "savedHotspot reads HOTSPOT_FILE through Hotspot.parseConfig"
wr=$(awk '/private boolean saveHotspot\(/{on=1} on{print} on&&/^    }$/{exit}' "$PA")
pin "$(grep -q 'Hotspot.configText(' <<<"$wr" && grep -q 'StoreInstaller.writeAtomic(' <<<"$wr" && grep -q 'HOTSPOT_FILE' <<<"$wr" && echo 0 || echo 1)" "saveHotspot writes Hotspot.configText to HOTSPOT_FILE with writeAtomic"
# the START reads the SAVED name and passphrase, never the fields
tap=$(awk '/private void hsTap\(/{on=1} on{print} on&&/^    }$/{exit}' "$PA")
pin "$(grep -qF 'final String[] saved = savedHotspot();' <<<"$tap" && grep -qF 'HotspotClient.start(ProfileActivity.this, type, saved[0], saved[1])' <<<"$tap" && [ "$(printf '%s\n' "$tap" | grep -c 'getText(')" -eq 0 ] && echo 0 || echo 1)" "the START sends the saved name and passphrase (savedHotspot), not the fields' text"
pin "$([ "$(printf '%s\n' "$region" | grep -c 'HotspotClient.start(')" -eq 1 ] && echo 0 || echo 1)" "one START call site"
# nothing in the screen logs, shows in a notice or sends to the daemon the name or passphrase
bad=$(printf '%s\n' "$region" | perl -0ne 'while (/((?:Log\.|Toast\.makeText|noticeSheet\(|sendDaemon\()[^;]*;)/g) { my $c = $1; print "$c\n" if $c =~ /\b(?:nameF|pwF|cfg|saved|ssid|pass|n|p)\b|\.getText\(/ }')
pin "$([ -z "$bad" ] && echo 0 || echo 1)" "no Log, notice sheet, Toast or sendDaemon statement in the hotspot screen names the name or passphrase"
# NWP-20261225-18 (docs/product-decisions.md 2026-12-03, the toasts go): the screen's notices are sheets by kind. A bad
# field, a failed save, a refused START and an unconfirmed tap are WARNING; a confirmed on is ROUTINE (it holds only
# while signed in); a confirmed off and a save are echoes. A save shows on the button, "Saved", until either field is
# edited ("Save" again). Read as source: javac here cannot run an Android TextWatcher.
sh=$(awk '/private void showHotspot\(\)/{on=1} on{print} on&&/^    }$/{exit}' "$PA")
pin "$([ -n "$sh" ] && echo 0 || echo 1)" "ProfileActivity: showHotspot found"
pin "$([ -n "$sh" ] && [ -n "$tap" ] && [ "$(printf '%s\n%s\n' "$sh" "$tap" | grep -c 'Toast')" -eq 0 ] && echo 0 || echo 1)" "showHotspot and hsTap hold no Toast"
pin "$(grep -qxF '            if (!Hotspot.validSsid(n)) noticeSheet(PopupSheet.Tone.WARNING, HS_BAD_NAME);' <<<"$sh" && grep -qxF '            else if (!Hotspot.validPassphrase(p)) noticeSheet(PopupSheet.Tone.WARNING, HS_BAD_PASS);' <<<"$sh" && grep -qxF "            else noticeSheet(PopupSheet.Tone.WARNING, \"Couldn't save — try again.\");" <<<"$sh" && echo 0 || echo 1)" "a bad name, a bad passphrase and a failed save each show a WARNING sheet"
pin "$([ "$(printf '%s\n' "$sh" | grep -cF 'save.setText("Saved")')" -eq 1 ] && grep -qxF '            else if (saveHotspot(n, p)) save.setText("Saved");' <<<"$sh" && echo 0 || echo 1)" "the button reads Saved only when saveHotspot(n, p) returned true"
sv=$(printf '%s\n' "$sh" | grep -nF 'final Button save = accentBtn("Save");' | cut -d: -f1)
cl=$(printf '%s\n' "$sh" | grep -nF 'save.setOnClickListener(' | cut -d: -f1)
nw=$(printf '%s\n' "$sh" | grep -nE '^ *nameF\.addTextChangedListener\(' | cut -d: -f1)
pw=$(printf '%s\n' "$sh" | grep -nE '^ *pwF\.addTextChangedListener\(' | cut -d: -f1)
pin "$([ "$(printf '%s\n' "$sh" | grep -c 'addTextChangedListener(')" -eq 2 ] && [ -n "$sv" ] && [ -n "$cl" ] && [ -n "$nw" ] && [ -n "$pw" ] && [ "$(printf '%s\n' "$nw" | wc -l)" -eq 1 ] && [ "$(printf '%s\n' "$pw" | wc -l)" -eq 1 ] && [ "$nw" -gt "$sv" ] && [ "$pw" -gt "$sv" ] && [ "$nw" -lt "$cl" ] && [ "$pw" -lt "$cl" ] && echo 0 || echo 1)" "one TextWatcher registration on nameF and one on pwF, after the Save button and before its click listener"
pin "$(printf '%s\n' "$sh" | perl -0ne 'exit(/public void afterTextChanged\(android\.text\.Editable s\) \{\s*save\.setText\("Save"\);\s*\}/ ? 0 : 1)' && echo 0 || echo 1)" "the watcher's afterTextChanged sets the button back to Save"
pin "$(grep -qxF '            noticeSheet(PopupSheet.Tone.WARNING, why);' <<<"$tap" && grep -qxF '                if (!confirmed) noticeSheet(PopupSheet.Tone.WARNING, Hotspot.toast(type, on, reply));' <<<"$tap" && grep -qxF '                else if (on) noticeSheet(PopupSheet.Tone.ROUTINE, Hotspot.toast(type, on, reply));' <<<"$tap" && [ "$(printf '%s\n' "$tap" | grep -c 'noticeSheet(')" -eq 3 ] && echo 0 || echo 1)" "hsTap: a refused START and an unconfirmed tap are WARNING, a confirmed on ROUTINE, a confirmed off nothing"
pin "$([ "$(printf '%s\n' "$region" | grep -c 'sendDaemon(')" -eq 0 ] && echo 0 || echo 1)" "the hotspot screen sends nothing to the daemon socket"
# HotspotClient: the bind, the bounded wait, the unbind in a finally, no Log/Toast
HC="$(dirname "$PA")/HotspotClient.java"
pin "$([ -f "$HC" ] && grep -qF 'bindServiceAsUser(i, conn, Context.BIND_AUTO_CREATE, UserHandle.SYSTEM)' "$HC" && grep -qF 'up.await(BIND_WAIT_MS' "$HC" && grep -qF 'BIND_WAIT_MS = 5_000' "$HC" && grep -qF 'unbindService(conn)' "$HC" && [ "$(grep -cE 'Log\.|Toast' "$HC" || true)" -eq 0 ] && echo 0 || echo 1)" "HotspotClient binds user 0, waits 5 s, unbinds, and logs nothing"
# prefsText and prefsUpdated stay free of the hotspot (it is not a nowhere-prefs key)
for fn in 'static String prefsUpdated(' 'static String prefsText('; do
  b=$(awk -v f="$fn" 'index($0,f){on=1} on{print} on&&/^    }$/{exit}' "$PA")
  pin "$([ -n "$b" ] && ! grep -qi 'hotspot' <<<"$b" && echo 0 || echo 1)" "$fn... has no hotspot key"
done
[ "$fail" -eq 0 ] && { echo "hotspot pins passed"; exit 0; }
exit 1
