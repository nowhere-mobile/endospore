#!/usr/bin/env bash
# test-daemon-verb-readers.sh [<src-dir>] [--mutate] -- NWP-20261027-10: a verb that any chooser site reads
# multi-line is read multi-line at EVERY chooser site.
#
# WHY THIS IS COMMITTED. DaemonSocket.roundTrip returns the FIRST reply line and nothing else. Twice that
# shipped as a silent production no-op: GET-BINDINGS read with the one-line helper showed every SIM as not
# bound, and the #176 outbound lock did nothing. NWP-20261011-63 made a one-line read LOG when more lines are
# already buffered (DaemonSocket.moreBuffered), but that is a non-blocking ready(): on a loaded phone the second
# line lands after the first readLine returns and the read is silent again. The GET-SEAL-BLIND regression
# (fixed by NWP-20261006-23) was exactly that shape: read with the one-line sendDaemon, so the refused-logoff
# dialog never named the blocking app. A new screen reaches for sendDaemon because it is the default helper;
# nothing failed when it did. Backlog row: "`DaemonSocket.roundTrip` silently truncates every reply to its first
# line" (§B).
#
# WHAT IT SCANS. Chooser SOURCE only (src/com/nowhere/chooser/*.java, or the directory given as an argument), no
# javac. Comments are dropped first (chooser comments quote calls such as sendDaemon("GET-BINDINGS\n")).
# Every method that sends a request and reads the reply is classified by what it returns:
#   ONE_LINE  the first reply line (DaemonSocket.roundTrip and the per-file wrappers around it)
#   MULTI     every line, or a length-framed body (roundTripLines*, lenReply and their wrappers)
#   INLINE    opens DaemonSocket.connect() and reads a fixed verb itself
# A call's VERB is the text after the opening quote of its first argument, up to the first \n or the closing
# quote (daemonCmd("GET-OTA-TIME") has no \n). A call is matched with a word boundary and its own file, so
# readLine( is never StoreService line( and DaemonSocket.lenReply( is never StoreService lenReply(.
#
# RULES (a finding prints as `File:line VERB helper rule <x>`):
#   i    a ONE_LINE call names a KNOWN_MULTI verb and the site is not pinned in ARG_DEPENDENT
#   ii   a MULTI call names a verb that is not in KNOWN_MULTI -- a new multi-line verb is added there on purpose,
#        which is what makes rule i cover it
#   iii  a helper call whose first argument is not a literal and whose File:method is not in NONLITERAL, so the
#        scan is never silently blind to a variable-built request. A helper's own body (it passes its parameter
#        on) is exempt.
#   iv   a method that calls DaemonSocket.connect() is in none of ONE_LINE, MULTI or INLINE. A method that only
#        calls the DaemonSocket helpers is a CALLER, checked call by call under i-iii, not a reader to classify.
#   v    an ARG_DEPENDENT, INLINE, NONLITERAL, BUSY_READERS or helper pin no longer matches anything in the
#        sources, so a stale pin cannot pile up
#   vi   a call (literal, NONLITERAL or INLINE) names a verb of the daemon's TryLock set and its File:method is not
#        in BUSY_READERS (NWP-20261227-05). Those verbs answer BUSY instead of waiting on sessionMu; backlog row
#        "P1: every user-facing daemon read/write that times out fails SILENTLY, and the silence is
#        indistinguishable from a real answer" (§B). A new sender says how it reads BUSY before CI passes:
#          copy          a copy class renders BUSY as "nothing changed, try again"
#          retry         the sender asks again while the reply is BUSY
#          ignored-safe  the sender drops the reply, and a BUSY there loses nothing (the reason says why)
#        The TryLock set is PARSED from core/agent/main.go (DAEMON_MAIN overrides the path): the name == "X"
#        literals of the if that guards `if !sessionMu.TryLock()`. A BUSY_READERS entry whose class word is not one
#        of the three, or a File:method listed twice, is a rule-vi finding too.
# ARG_DEPENDENT carries the COUNT of one-line calls of the verb in that method. The exemption holds only while
# the count equals the pin: REPORT-ISSUE is read one-line by the SEND and multi-line by the PREVIEW in the same
# method, so a preview turned into sendDaemon (count 2) is a rule-i finding, not an exempt site.
# CONTROLS: at least one ONE_LINE call, one MULTI call, and roundTripLines("GET-BINDINGS must be found, so
# "no findings" can never mean "no input". The TryLock parse must find at least 25 verbs, BACKUP among them
# (rule vi-control).
#
# NfcFido2.run(<activity>, "<VERB>\n", ...) sends its SECOND argument over the APDU shuttle, so rule vi reads that
# argument as the verb (a non-literal one is rule iii unless NONLITERAL resolves it). At least one NfcFido2.run call
# must be found (rule vi-control), so the scan never goes blind to that sender.
#
# LIMITS. Line-wise: a helper name split from its ( by a newline is missed (none exists). The scan cannot see the
# daemon side: a verb whose daemon reply is multi-line but which NO chooser site reads multi-line is not in
# KNOWN_MULTI and is still caught only by moreBuffered's best effort.
#
#   bash test-daemon-verb-readers.sh            # the scan
#   bash test-daemon-verb-readers.sh --mutate   # ... plus mutants that must each CONVICT the suite
#   bash test-daemon-verb-readers.sh <dir>      # scan another copy of the sources
set -uo pipefail

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/src/com/nowhere/chooser"; MUTATE=0
for a in "$@"; do case $a in --mutate) MUTATE=1 ;; *) SRC=$a ;; esac; done
[ -d "$SRC" ] || { echo "no such directory: $SRC" >&2; exit 2; }
MAIN_GO=${DAEMON_MAIN:-$HERE/../agent/main.go}
[ -f "$MAIN_GO" ] || { echo "no such file: $MAIN_GO" >&2; exit 2; }

# trylock_verbs <main.go>: the name == "X" literals of the if that guards the first `if !sessionMu.TryLock()`,
# one per line (comment lines skipped). Prints nothing when that shape is not found; the scan's control fails then.
trylock_verbs() {
  awk '
/^[ \t]*\/\// { next }
{ L[++n] = $0 }
/if !sessionMu\.TryLock\(\)/ && !t { t = n }
END {
  if (!t) exit 0
  for (s = t - 1; s > 0; s--) if (L[s] ~ /^[ \t]*if name == "/) break
  if (s == 0) exit 0
  for (i = s; i < t; i++) {
    x = L[i]
    while (match(x, /name == "[A-Z0-9-]+"/)) { print substr(x, RSTART + 9, RLENGTH - 10); x = substr(x, RSTART + RLENGTH) }
    if (L[i] ~ /\{[ \t]*$/) break
  }
}' "$1"
}

# name File. DaemonSocket helpers match the qualified form DaemonSocket.<name>( in every file; every other
# helper is private and matches unqualified, in its own file only.
export ONE_LINE='roundTrip DaemonSocket
sendDaemon ChooserActivity
daemonCmd ChooserActivity
pollDaemon ChooserActivity
sendDaemon ProfileActivity
sendDaemonReply ProfileActivity
line StoreService
daemon UnarchiveService
send WifiMirror
send GateTrace'
export MULTI='roundTripLines DaemonSocket
roundTripLinesRaw DaemonSocket
roundTripLinesOrNull DaemonSocket
lenReply DaemonSocket
sendDaemonLines ChooserActivity
sendDaemonMulti ProfileActivity
daemonLenReply ProfileActivity
lenReply StoreService
fetchVerdict StoreService'
# File:method VERB shape. Readers that open connect() and write a fixed verb themselves.
export INLINE='ProfileActivity:sendExport EXPORT one-line
ProfileActivity:doLogoffImpl LOGOUT WAIT-lines+one-line
ProfileActivity:sealStatus SEAL-STATUS one-line+conditional-REASON-or-EST
ChooserActivity:roamInStreaming ROAM-IN streamed
ChooserActivity:createStreaming - streamed # CREATE / CREATE-CODE come from the caller (NWP-20261120-06)
UnarchiveService:daemonMaterialize MATERIALIZE-APP-PROG streamed
NfcFido2:shuttle - apdu-shuttle # the FIDO2-NFC-* verb comes from the caller'
# File:method -> VERB[,VERB]. Helper calls whose first argument is not a literal, resolved by hand.
export NONLITERAL='ChooserActivity:ownerKeyAsync -> OWNER-KEY-NEW,OWNER-KEY-ENSURE # msg = verb + ...
ChooserActivity:changeOwnerPass -> OWNER-KEY-REWRAP # OwnerPassChange.rewrapRequest
RelayRing:ring -> RELAY-RING # RelayCalls.ringFrame, a one-line ERR-OFF / DENIED / ERR / OK <class> / OK ring reply (NWP-20261128-67)
RelayRing:cancel -> RELAY-RING-CANCEL # RelayCalls.cancelFrame, a one-line ERR-OFF / DENIED / ERR / ERR-NOCALL / OK cancel reply
RelayHandoffReceiver:open -> RELAY-OPEN # RelayCalls.openFrame, a one-line reply (OK ring ... / OK cancel ... / ERR-...) (NWP-20261220-18)
RelayHandoffReceiver:repair -> RELAY-PAIR # RelayCalls.pairFrame per SIM RELAY-STATUS lists on, a one-line OK / OK UNCHANGED / ERR-... reply (NWP-20261221-05)
RelayHandoffReceiver:repairLater -> RELAY-ENDPOINT # RelayCalls.endpointFrame, a one-line OK / OK UNCHANGED / ERR-... / BUSY reply (NWP-20261224-11)
RelayHandoffReceiver:accept -> RELAY-ACCEPT # RelayCalls.acceptFrame, a one-line OK sent / ERR-NOSESSION / ERR-OFF / DENIED / ERR reply (NWP-20261227-15)
RelayHandoffReceiver:outcome -> RELAY-OUTCOME # RelayCalls.outcomeFrame, a one-line OK <class> / OK - / ERR-OFF / DENIED / ERR reply (NWP-20261227-15)
RelayHandoffReceiver:hangup -> RELAY-HANGUP # RelayCalls.hangupFrame, a one-line OK / OK UNCHANGED / ERR-OFF / DENIED / ERR reply (NWP-20261227-15)
RelayHandoffReceiver:push -> RELAY-PUSH # RelayCalls.pushFrame; one-line OK <b64> / OK OWN / ERR-... reply (NWP-20261227-11)
ChooserActivity:buildOwnerInboxScreen -> GET-OWNER-INBOX # ownerInboxReq, read with roundTripLinesOrNull
ChooserActivity:buildOwnerInboxItemScreen -> READ-OWNER-ITEM # ownerInboxReq, read with roundTripLines
ChooserActivity:doGateRollback -> ROLLBACK-GATE # gateRollbackRequest
ChooserActivity:refreshCreditLostNotice -> CLEAR-CREDIT-LOST # creditLostClearCommand
ChooserActivity:evictRecheck -> EVICT-RECHECK,EVICT-RECHECK-SAVED # WipeOnSave.recheckVerb
ChooserActivity:maybeMirrorWifi -> WIFI-ADOPT # WifiMirrorLine.adoptRequest
ChooserActivity:ensureUserSwitchWatcher -> SIGNIN-HOME # SigninHomeClock.onSwitched, a one-line OK / ERR-ARGS / ERR-STATE reply (NWP-20261211-16)
ChooserActivity:saveDeviceName -> SET-DEVICE-LABEL # DeviceName.request, a one-line OK / ERR-ARGS / ERR reply
ChooserActivity:buildRelayOwnerScreen -> SET-RELAY-OWNER # RelayOwnerSwitch.request(c), a one-line OK / ERR / ERR-NA / DENIED reply (NWP-20261230-12)
ChooserActivity:startSyncStatusWatcher -> PREFETCH-ARM,PREFETCH-DISARM,REKEY-WAIT-NET,REKEY-WAIT-WIFI,REKEY-ARM,REKEY-WAIT-BATTERY # ternaries
ProfileActivity:doLogoffImpl -> EXPECT-SHRINK-INFERRED # StringBuilder ip
ProfileActivity:runTieVerb -> SE-TIE,SE-UNTIE # verb parameter
ProfileActivity:addCreditsScreen -> CLAIM,CLAIM2 # PlanChoice.claimRequest
ProfileActivity:buildStorageCard -> REPAIR-WALLET # WalletRepairCopy.CHECK_REQUEST / CONFIRM_REQUEST, one-line replies
ProfileActivity:showConfirm -> GET-CLAIM-NOTICE,CLAIM-NOTICE-SHOWN # ClaimNoticeCopy.GET_REQUEST / ackRequest(n), one-line replies
ProfileActivity:relayHereRow -> RELAY-HERE-SET # RelayCalls.hereSetFrame(off), a one-line OK / OK UNCHANGED / OK OWN / ERR-... reply (NWP-20261228-11)
ProfileActivity:relayCallsRow -> RELAY-PAIR,RELAY-OFF # a ternary on the switch state: RelayCalls.pairFrame (NWP-20261220-18) or the RELAY-OFF literal, a one-line OK / OK UNCHANGED / ERR-... reply (NWP-20261217-11)
ProfileActivity:addDeleteFolderLink -> DELETE-MEDIA-FOLDER # DeleteFolderPlan.queryRequest read with sendDaemonMulti (OK <token> <n>, then one line per file); applyRequest read with sendDaemon, a one-line OK <deleted> <skipped> <failed> / refusal reply (NWP-20261218-14)
ProfileActivity:showPortableKeys -> PORTABLE-KEYS-SET # PortableKeys.setFrame(on), a one-line OK / ERR-NEEDKEY / ERR-ARG / ERR-NOSESSION / ERR-NOTSTORED / ERR / BUSY reply (NWP-20261228-18)
ProfileActivity:probeSession -> GET-SESSION-TYPE,GET-OFFLINE,GET-SESSION-NAME,OTA-AFTER-LOGOFF # the Sender ProfileProbe.run asks (the verb comes from ProfileProbe), one-line replies; OTA-STATUS stays a literal roundTripLines
TelArrival:untilAnswered -> SEAL-TEL,SEAL-MMS # telRequest / mmsRequest from SmsDeliverReceiver
UnarchiveService:sweepAuto -> AUTO-SWEEP-APP # SweepOutcome.request, a one-line OK / ERR-ARG reply
UnarchiveService:sweepStallSend -> AUTO-SWEEP-STEP # SweepStall.request, a one-line OK / ERR-ARG reply
UnarchiveService:sendSweepHold -> SET-SWEEP-HOLD # SweepHold.wire, a one-line reply (NWP-20261217-24)
SkipNoticeActivity:markShown -> SKIP-NOTICE-SHOWN # SkipNoticeCopy.shownRequest, a one-line OK / ERR reply
GateTrace:ev -> GATE-TRACE # both ev overloads pass a token to send
UnarchiveService:restoreOnlyListLocked -> RESTORE-ODDATA # OdRestoreList.request, a list of 2..CHUNK names, read with roundTripLines: one "<pkg> <reply>" line per app, then END <n> (NWP-20261128-16)
ShrinkAndroidSender:send -> EXPECT-SHRINK-ANDROID # ShrinkAndroidArm.payload, a one-line OK / NONE / ERR / BUSY reply (NWP-20261210-01)'
# VERB File:method COUNT # why the one-line read is correct. COUNT = one-line calls of VERB in that method.
export ARG_DEPENDENT='REPORT-ISSUE ProfileActivity:sendReportOn 1 # the send (reportRequestJson(.., false)) gets one OK <ticket> / ERR-... line; core/agent report_issue.go handleReportIssue writes more only for the preview
REPORT-ISSUE ChooserActivity:sendGateReportOn 1 # same: gateReportJson(.., false) is the send; handleReportIssue answers it with one line
GET-OTA-TIME ChooserActivity:otaTimeCheck 1 # core/agent main.go name == "GET-OTA-TIME" writes exactly one line (otaTimeGet(): HH:MM or empty)
GET-OTA-TIME ChooserActivity:onResume 1 # same arm, always one line
GET-OTA-TIME ChooserActivity:showOtaTimePicker 1 # same arm, always one line
FETCH-APP UnarchiveService:tapUpdateLocked 1 # sends no progress opt-in, so core/agent catalog.go handleFetchApp writes exactly one line
REPORT-ISSUE DiagReportJob:sendScheduled 1 # the scheduled send (preview false) gets one OK <ticket> / ERR-... line; core/agent report_issue.go handleReportIssue writes more only for the preview
RESTORE-ODDATA OdDataBarrierHost:retry 1 # one name, as AppInstallReceiver:heal below
RESTORE-ODDATA AppInstallReceiver:heal 1 # the one-name form answers one line (core/agent app_code.go handleRestoreOdData, len(pkgs) == 1); only a list of 2+ names answers per-package lines and END
RESTORE-ODDATA ChooserActivity:installRoamedAppCode 1 # same: one name, one line
RESTORE-ODDATA UnarchiveService:restoreOnlyLocked 1 # same: one name, one line; the list goes through restoreOnlyListLocked (NWP-20261128-16)
RESTORE-ODDATA UnarchiveService:materializeLocked 1 # same: one name, one line
RESTORE-ODDATA UnarchiveService:materializeMember 1 # same: one name, one line'
# Every verb read through a MULTI helper.
# File:method class # why. Every chooser sender of a TryLock verb (rule vi) and how it reads a BUSY reply.
export BUSY_READERS='ChooserActivity:buildBindSimScreen copy # SET-SIM-RELAY RelaySwitch.afterSet, SET-BINDING result BUSY, DELETE-BINDING and SET-SIM-MINE BindingMarks: "busy, try again"
ChooserActivity:confirmRepairBindings copy # BindingsRepair.outcome: "the phone is busy — try again"
HealthFixReceiver:backupUntilNotBusy retry # BACKUP, the Back up now of the save-failing notice: asked again while BUSY, 3 asks 2000 ms apart (NWP-20261227-10)
ProfileActivity:addCreditsScreen retry # backupUntilTaken asks BACKUP again on BUSY or no answer (NWP-20261227-05)
ProfileActivity:applyStorageDrop copy # EXPECT-SHRINK: StorageDropCopy.line, a WARNING that nothing was turned off
ProfileActivity:confirmRemoveKey copy # REMOVE-FIDO2-KEY: Fido2KeyList, a BUSY is "nothing changed"
ProfileActivity:doBackup copy # BACKUP: BackupNowReply, a BUSY save-in-flight joins it, any other BUSY is "busy, try again"
ProfileActivity:doDeleteSnapshot copy # DELETE-SNAPSHOT: SnapshotCopy, "busy right now, nothing was deleted"
ProfileActivity:doLogoffImpl ignored-safe # EXPECT-SHRINK and EXPECT-SHRINK-INFERRED: the seal is refused and the old head survives; the next logoff retries
ProfileActivity:doRollback copy # ROLLBACK: SnapshotCopy, "busy right now, nothing was restored"
ProfileActivity:endUnsaved copy # END-UNSAVED: endUnsavedReplyMessage
ProfileActivity:openRelayCalls retry # RELAY-STATUS and RELAY-HERE: CallsWait.untilFree, asked 2000 ms apart while BUSY (up to 900 asks, 30 minutes, with WAIT_CHECK) or empty (4 asks), while the screen is shown (NWP-20270101-13)
ProfileActivity:probeRelayCalls retry # RELAY-STATUS: RelayCalls.untilNotBusy, 4 asks 2000 ms apart (NWP-20261227-05)
ProfileActivity:relayCallsRow retry # RELAY-PAIR / RELAY-OFF: CallsWait.untilFree holds the change while BUSY (WAIT_SET, up to 900 asks 2000 ms apart) and sends it once the lock is free; a last reply RelayCalls.toggled reads as REVERT flips the switch back with RELAY_FAILED (NWP-20270101-13)
ProfileActivity:relayHereRow retry # RELAY-HERE-SET: CallsWait.untilFree holds the change while BUSY (WAIT_SET, up to 900 asks 2000 ms apart) and sends it once the lock is free; a last reply RelayCalls.toggled reads as REVERT flips the switch back with RELAY_FAILED (NWP-20270101-13)
ProfileActivity:rereadRelayHere retry # RELAY-STATUS and RELAY-HERE: RelayCalls.untilNotBusy, 4 asks 2000 ms apart each (NWP-20261227-05, NWP-20261228-11; rereadRelayCalls hands its re-read here)
ProfileActivity:restartUnsaved copy # RESTART-UNSAVED: endUnsavedReplyMessage
ProfileActivity:runTieVerb copy # SE-TIE / SE-UNTIE: TieCopy, "busy saving, nothing changed"
ProfileActivity:sessionSimRow retry # RELAY-STATUS: RelayCalls.untilNotBusy, 4 asks 2000 ms apart (NWP-20261227-05)
ProfileActivity:showAddSecurityKey copy # ENROLL-FIDO2: Fido2KeyList.enrollText; FIDO2-NFC-ENROLL-FINISH (NfcFido2.run): Fido2KeyList.nfcFinishText; both "busy saving, nothing changed"
ProfileActivity:showChangePass copy # ROTATE: RotateCopy, "a save is running right now"
ProfileActivity:showDeleteConfirm copy # DELETE: deleteSucceeded is false, the failure copy names BUSY
ProfileActivity:showPortableKeys retry # PORTABLE-KEYS-STATUS and -SET through RelayCalls.untilNotBusy, 4 asks 2000 ms apart; a last BUSY shows BUSY_LINE (NWP-20261228-18)
ProfileActivity:showSessionPin copy # SET-PIN: PinCopy, "a save is running, nothing changed"
RelayHandoffReceiver:repair retry # RELAY-STATUS and each RELAY-PAIR through RelayCalls.untilNotBusy (NWP-20261224-11)
RelayHandoffReceiver:repairAtSignIn retry # RELAY-ENDPOINT-GET through RelayCalls.untilNotBusy
RelayHandoffReceiver:push retry # RELAY-PUSH through RelayCalls.untilNotBusy; a BUSY wrote nothing (NWP-20261227-11)
RelayHandoffReceiver:repairLater retry # RELAY-ENDPOINT through RelayCalls.untilNotBusy
RelayHandoffReceiver:state copy # RELAY-STATUS: RelayCalls.stateWord gives the relay app "unknown", never "off"
ShrinkAndroidSender:send retry # EXPECT-SHRINK-ANDROID: a BUSY keeps the state and the sender asks again (NWP-20261210-01)'
export KNOWN_MULTI='FETCH-APP FETCH-ICON GET-APPS GET-BEHIND GET-BINDINGS GET-CATALOG GET-DISCARD-NOTICE GET-DISCARD-NOW GET-DOZE-APPS GET-HEALTH GET-INGEST GET-LOGOFF-REFUSAL
GET-MEDIA-APP-PROGRESS GET-MEDIA-HELD-APPS GET-MEDIA-STATUS GET-OTA-TIME GET-OWNER-INBOX GET-PREFS GET-REC-PLAN GET-REC-RECORD-PLAN GET-REC-TEXT-PLAN GET-RELOGIN GET-SEAL-BLIND
GET-SNAPSHOTS GET-STORAGE-BREAKDOWN GET-STORAGE-BREAKDOWN-CACHED GET-STORE GET-TELINGEST GET-WIFI-MIRROR GRANT-PERMS LIST-FIDO2
LIST-MEDIA-APPS LIST-UNITS OTA-NOTES OTA-STATUS READ-OWNER-ITEM RELAY-STATUS REPORT-ISSUE RESTORE-ODDATA
SEAL-DELTA SEAL-DELTA-WALK SEARCH-APPS SE-PROGRESS TEL-LIVE-OWNED TEL-OWNED-ICCIDS TEL-OWNED-LABELS'

# The scanner: one awk program over every file. Prints findings and a summary; exits 1 on any finding.
AWK_PROG=$(cat <<'AWK_END'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function loadlist(env, arr, n, i, parts, line, k) {
  n = split(ENVIRON[env], parts, "\n")
  for (i = 1; i <= n; i++) {
    line = parts[i]; sub(/[ \t]*#.*$/, "", line); line = trim(line)
    if (line != "") arr[++arr[0]] = line
  }
}
# code(line): the line with a // comment dropped (string and char literals respected); comment-only lines blank.
function code(s,    t, i, c, n, out, q) {
  t = s; sub(/^[ \t]+/, "", t)
  if (t ~ /^\*/ || t ~ /^\/\*/) return ""
  n = length(s); out = ""; q = 0
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (q == 1) {
      out = out c
      if (c == "\\") { out = out substr(s, i + 1, 1); i++ }
      else if (c == "\"") q = 0
    } else if (q == 2) {
      out = out c
      if (c == "\\") { out = out substr(s, i + 1, 1); i++ }
      else if (c == "'") q = 0
    } else if (c == "\"") { q = 1; out = out c }
    else if (c == "'") { q = 2; out = out c }
    else if (c == "/" && substr(s, i + 1, 1) == "/") break
    else out = out c
  }
  return out
}
# member(line): the declared name when this is a 4-space-indent member line (method or field), else "".
function member(s,    t, p, q, pos, pre, m) {
  if (s !~ /^    [A-Za-z@]/) return ""
  t = substr(s, 5); sub(/^@[A-Za-z]+ +/, "", t)
  if (t ~ /^(return|new|if|else|for|while|throw|switch|case|try|catch|do)([^A-Za-z0-9_]|$)/) return ""
  p = index(t, "("); q = index(t, " =")
  pos = 0
  if (p > 0) pos = p
  if (q > 0 && (pos == 0 || q < pos)) pos = q
  if (pos == 0) return ""
  pre = substr(t, 1, pos - 1)
  if (match(pre, /[A-Za-z_][A-Za-z0-9_]*[ \t]*$/)) { m = substr(pre, RSTART, RLENGTH); sub(/[ \t]+$/, "", m); return m }
  return ""
}
# verbOf(arg): the verb of a literal first argument (text after the opening quote up to \n or the closing quote).
function verbOf(a,    s, i, j) {
  s = substr(a, 2)
  i = index(s, "\\n"); j = index(s, "\"")
  if (i == 0 || (j > 0 && j < i)) i = j
  if (i == 0) return "?"
  return substr(s, 1, i - 1)
}
function addfind(file, ln, verb, helper, rule) {
  printf "%s:%s %s %s rule %s\n", file, ln, verb, helper, rule
  nfind++
}
# busy(): rule vi for one TryLock verb sent from member mem.
function busy(file, ln, verb, helper, mem) {
  if (mem in BR) BRUSED[mem] = 1
  else addfind(file ".java", ln, verb, helper, "vi in " mem)
}
BEGIN {
  loadlist("ONE_LINE", L1); loadlist("MULTI", LM); loadlist("INLINE", LI)
  loadlist("NONLITERAL", LN); loadlist("ARG_DEPENDENT", LA); loadlist("TRYLOCK", LT); loadlist("BUSY_READERS", LB)
  for (i = 1; i <= LT[0]; i++) TL[LT[i]] = 1
  for (i = 1; i <= LB[0]; i++) { split(LB[i], ar, " ")
    if (ar[1] in BR) addfind(ar[1], "-", "-", "BUSY_READERS listed twice", "vi")
    if (ar[2] != "copy" && ar[2] != "retry" && ar[2] != "ignored-safe") addfind(ar[1], "-", ar[2], "BUSY_READERS class word", "vi")
    BR[ar[1]] = ar[2] }
  for (i = 1; i <= L1[0]; i++) { split(L1[i], ar, " "); H[ar[1], ar[2]] = "O"; HF[ar[1] SUBSEP ar[2]] = 1 }
  for (i = 1; i <= LM[0]; i++) { split(LM[i], ar, " "); H[ar[1], ar[2]] = "M" }
  for (i = 1; i <= LI[0]; i++) { split(LI[i], ar, " "); INL[ar[1]] = ar[2] }
  for (i = 1; i <= LN[0]; i++) { split(LN[i], ar, " -> "); NL[ar[1]] = ar[2] }
  for (i = 1; i <= LA[0]; i++) { split(LA[i], ar, " "); AD[ar[1], ar[2]] = ar[3]; ADK[++nad] = ar[1] SUBSEP ar[2] }
  km = ENVIRON["KNOWN_MULTI"]; gsub(/[ \t\n]+/, "\n", km); ENVIRON["KNOWN_MULTI"] = km; loadlist("KNOWN_MULTI", LK)
  for (i = 1; i <= LK[0]; i++) KM[LK[i]] = 1
  nf = 0
}
FNR == 1 { nf++; fname[nf] = FILENAME; sub(/^.*\//, "", fname[nf]); sub(/\.java$/, "", fname[nf]); cnt[nf] = 0 }
{ cnt[nf]++; src[nf, cnt[nf]] = code($0) }
END {
  # nfind is NOT reset here: BEGIN's BUSY_READERS checks (class word, listed twice) have already counted.
  nOne = 0; nMulti = 0; ctlBind = 0; nnfc = 0
  # pass 1: members, calls, connect() lines, string verbs per member
  for (fi = 1; fi <= nf; fi++) {
    F = fname[fi]; cur = ""
    for (n = 1; n <= cnt[fi]; n++) {
      s = src[fi, n]
      m = member(s)
      if (m != "") { cur = m; MEM[F ":" m] = 1 }
      key = F ":" cur
      # string verbs held by the member
      t = s
      while (match(t, /"[A-Z][A-Z0-9-]+(\\n|")/)) {
        v = substr(t, RSTART + 1, RLENGTH - 1); sub(/(\\n|")$/, "", v)
        HOLDS[key SUBSEP v] = 1
        t = substr(t, RSTART + RLENGTH)
      }
      # connect()
      t = s
      if (F == "DaemonSocket") ok = (t ~ /(^|[^A-Za-z0-9_.])connect\(/ && m == "") ; else ok = (t ~ /DaemonSocket\.connect\(/)
      if (ok && cur != "") { CONN[key] = 1; CONNLINE[key] = n }
      if (F == "DaemonSocket") continue
      # helper calls
      t = s
      while (match(t, /[A-Za-z_][A-Za-z0-9_.]*\(/)) {
        tok = substr(t, RSTART, RLENGTH - 1)
        pre = substr(t, 1, RSTART - 1)
        rest = substr(t, RSTART + RLENGTH)
        t = rest
        helperfile = ""; name = tok
        if (tok == "NfcFido2.run") {
          # the verb is the SECOND argument: the text after the first comma (the first argument is the activity)
          a = rest
          if (match(a, /^[^,()]*,/)) a = trim(substr(a, RLENGTH + 1)); else a = ""
          if (a == "") {
            for (k = n + 1; k <= cnt[fi]; k++) { a = trim(src[fi, k]); if (a != "") break }
          }
          nnfc++; zF[nnfc] = F; zL[nnfc] = n; zM[nnfc] = cur
          if (substr(a, 1, 1) == "\"") { zLit[nnfc] = 1; zV[nnfc] = verbOf(a) } else { zLit[nnfc] = 0; zV[nnfc] = "?" }
          continue
        }
        if (tok ~ /^DaemonSocket\./) { name = substr(tok, 14); helperfile = "DaemonSocket" }
        else if (tok ~ /\./) continue
        else helperfile = F
        if (!((name, helperfile) in H)) continue
        # declaration: a type word before the name and the line opens a body / throws. A lambda arrow before the
        # name is a call, not a type (NWP-20261227-05: backupUntilTaken(() -> sendDaemon("BACKUP\n"), .., ms -> {).
        p2 = pre; sub(/[ \t]+$/, "", p2)
        if (p2 != "" && p2 ~ /[A-Za-z0-9_>\]]$/ && p2 !~ /->$/ && p2 !~ /(^|[^A-Za-z0-9_])(return|new|else|throw|case)$/ && (s ~ /\{[ \t]*$/ || s ~ /throws/)) continue
        # first argument
        a = trim(rest)
        if (a == "") {
          for (k = n + 1; k <= cnt[fi]; k++) { a = trim(src[fi, k]); if (a != "") break }
        }
        kind = H[name, helperfile]
        if (substr(a, 1, 1) == "\"") { lit = 1; verb = verbOf(a) } else { lit = 0; verb = "?" }
        nc++; cF[nc] = F; cL[nc] = n; cM[nc] = cur; cH[nc] = name; cK[nc] = kind; cV[nc] = verb; cLit[nc] = lit
        cHF[nc] = helperfile
        if (kind == "O") { nOne++; if (lit) ONECNT[verb SUBSEP F ":" cur]++ } else nMulti++
        if (kind == "M" && name == "roundTripLines" && verb == "GET-BINDINGS") ctlBind = 1
        if (kind == "M" && lit) SEENVERB[verb] = 1
      }
    }
  }
  # pass 2: rules over the calls
  for (c = 1; c <= nc; c++) {
    F = cF[c]; mem = F ":" cM[c]; v = cV[c]
    # rule vi: the verbs this call sends (a helper's own body passes its parameter on and sends nothing itself)
    if (cLit[c]) { nsv = 1; sv[1] = v }
    else if (!((cM[c], F) in H) && (mem in NL)) nsv = split(NL[mem], sv, ",")
    else nsv = 0
    for (j = 1; j <= nsv; j++) if (sv[j] in TL) busy(F, cL[c], sv[j], cH[c], mem)
    if (!cLit[c]) {
      # a helper's own body passes its parameter on
      if ((cM[c], F) in H) continue
      if (mem in NL) { NLUSED[mem] = 1
        if (cK[c] == "O") { nv = split(NL[mem], vs, ","); for (j = 1; j <= nv; j++) if (vs[j] in KM) addfind(F ".java", cL[c], vs[j], cH[c], "i") }
        continue }
      addfind(F ".java", cL[c], "?", cH[c], "iii in " mem); continue
    }
    if (cK[c] == "M") { if (!(v in KM)) addfind(F ".java", cL[c], v, cH[c], "ii"); continue }
    if (v in KM) {
      if ((v, mem) in AD) { if (ONECNT[v SUBSEP mem] == AD[v, mem] + 0) { ADUSED[v SUBSEP mem] = 1; continue } }
      addfind(F ".java", cL[c], v, cH[c], "i in " mem)
    }
  }
  # rule vi (and iii) for NfcFido2.run senders: the second argument is the verb sent over the APDU shuttle
  for (z = 1; z <= nnfc; z++) {
    mem = zF[z] ":" zM[z]
    if (zLit[z]) { if (zV[z] in TL) busy(zF[z], zL[z], zV[z], "NfcFido2.run", mem); continue }
    if (mem in NL) { NLUSED[mem] = 1; nv = split(NL[mem], vs, ","); for (j = 1; j <= nv; j++) if (vs[j] in TL) busy(zF[z], zL[z], vs[j], "NfcFido2.run", mem); continue }
    addfind(zF[z] ".java", zL[z], "?", "NfcFido2.run", "iii in " mem)
  }
  for (key in INL) if (INL[key] in TL && (key in CONN)) { split(key, kp, ":"); busy(kp[1], CONNLINE[key], INL[key], "INLINE", key) }
  # rule iv: readers
  for (key in CONN) {
    split(key, kp, ":"); F = kp[1]; mname = kp[2]
    if (((mname, F) in H) || (key in INL)) { CONNUSED[key] = 1; continue }
    addfind(F ".java", CONNLINE[key], "-", mname, "iv")
  }
  # rule v: stale pins
  for (i = 1; i <= nad; i++) { split(ADK[i], kp, SUBSEP)
    if (!(ADK[i] in ADUSED) && ONECNT[ADK[i]] == 0) addfind(kp[2], "-", kp[1], "ARG_DEPENDENT", "v") }
  for (key in INL) {
    split(key, kp, ":")
    if (!(key in CONN) || (INL[key] != "-" && !((key SUBSEP INL[key]) in HOLDS))) addfind(kp[1] ".java", "-", INL[key], "INLINE " key, "v")
  }
  for (key in NL) if (!(key in NLUSED)) { split(key, kp, ":"); addfind(kp[1] ".java", "-", NL[key], "NONLITERAL " key, "v") }
  for (hk in H) { split(hk, kp, SUBSEP); if (!((kp[2] ":" kp[1]) in MEM)) addfind(kp[2] ".java", "-", kp[1], "helper", "v") }
  for (key in BR) if (!(key in BRUSED)) { split(key, kp, ":"); addfind(kp[1] ".java", "-", BR[key], "BUSY_READERS " key, "v") }
  # controls
  if (nOne == 0) { print "CONTROL FAIL: no ONE_LINE call found"; nfind++ }
  if (nMulti == 0) { print "CONTROL FAIL: no MULTI call found"; nfind++ }
  if (!ctlBind) { print "CONTROL FAIL: roundTripLines(\"GET-BINDINGS not seen as a MULTI call"; nfind++ }
  nt = 0; for (v in TL) nt++
  if (nt < 25 || !("BACKUP" in TL)) { printf "CONTROL FAIL: the TryLock parse of main.go found %d verb(s)%s rule vi-control\n", nt, ("BACKUP" in TL) ? "" : ", BACKUP not among them"; nfind++ }
  if (nnfc == 0) { print "CONTROL FAIL: no NfcFido2.run call found rule vi-control"; nfind++ }
  nv = 0; for (v in SEENVERB) nv++
  if (nfind > 0) { printf "FAIL: %d finding(s)\n", nfind; exit 1 }
  nbr = 0; for (key in BR) nbr++
  printf "PASS: %d one-line calls, %d multi calls, %d multi verbs, %d TryLock verbs, %d BUSY readers, %d NfcFido2.run calls\n", nOne, nMulti, nv, nt, nbr, nnfc
}
AWK_END
)

# scan <dir> [<main.go>]: print findings, return non-zero on any finding or failed control.
scan() {
  local dir=$1 main=${2:-$MAIN_GO} f
  local files=()
  for f in "$dir"/*.java; do files+=("$f"); done
  TRYLOCK=$(trylock_verbs "$main") awk "$AWK_PROG" "${files[@]}"
}

out=$(scan "$SRC"); rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || exit 1
[ "$MUTATE" -eq 1 ] || exit 0

# --mutate: each mutant is applied to a COPY of the sources and must make the scan fail with its own rule.
FAILS=0
bad() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }
# convict <Mn> <rule> <dir> [<main.go>]: the scan must exit non-zero and print a finding (or, for vi-control, the
# control line) for <rule>.
convict() {
  local id=$1 rule=$2 dir=$3 main=${4:-$MAIN_GO} res rc2 o
  o=$(mktemp -p "$W") || { bad "$id: no temp"; return; }
  scan "$dir" "$main" > "$o"; rc2=$?
  res=$(grep -E " rule $rule( |\$)" "$o")
  if [ "$rc2" -ne 0 ] && [ -n "$res" ]; then echo "CONVICTED $id (rule $rule)"
  else bad "$id: the scan did not fail with rule $rule (exit $rc2)"; fi
}
# mutant <Mn> <file> <sed-script>: copy the sources, apply sed to <file> in the copy; sets MDIR; fails if unchanged.
mutant() {
  local id=$1 file=$2 script=$3 d
  d=$(mktemp -d -p "$W") || { bad "$id: no temp"; return 1; }
  cp "$SRC"/*.java "$d"/
  sed -e "$script" "$SRC/$file" > "$d/$file"
  if cmp -s "$SRC/$file" "$d/$file"; then bad "$id: mutant changed nothing"; return 1; fi
  MDIR=$d
}
# plant <Mn> <file> <text>: add <text> as a new member before the last line of <file> in a copy.
plant() {
  local id=$1 file=$2 text=$3 d
  d=$(mktemp -d -p "$W") || { bad "$id: no temp"; return 1; }
  cp "$SRC"/*.java "$d"/
  [ "$(tail -n 1 "$d/$file")" = "}" ] || { bad "$id: $file does not end in a closing brace"; return 1; }
  sed '$d' "$SRC/$file" > "$d/$file"
  printf '%s\n}\n' "$text" >> "$d/$file"
  MDIR=$d
}

mutant M1 ChooserActivity.java 's/DaemonSocket\.roundTripLines("GET-BINDINGS\\n"/DaemonSocket.roundTrip("GET-BINDINGS\\n"/' && convict M1 i "$MDIR"
mutant M2 ProfileActivity.java 's/sendDaemonMulti("GET-SNAPSHOTS\\n"/sendDaemon("GET-SNAPSHOTS\\n"/' && convict M2 i "$MDIR"
mutant M3 StoreService.java '/line("GET-ENTITLEMENT\\n", READ_CAP_MS);/a\
            lenReply("NEW-MULTI-VERB\\n", READ_CAP_MS);' && convict M3 ii "$MDIR"
plant M4 GateAlarmActivity.java '    void m4Probe() { String q = "GET-BINDINGS\n"; DaemonSocket.roundTrip(q, 5000); }' && convict M4 iii "$MDIR"
plant M5 GateAlarmActivity.java '    private static String m5Probe() throws Exception {
        android.net.LocalSocket s = DaemonSocket.connect();
        return new java.io.BufferedReader(new java.io.InputStreamReader(s.getInputStream())).readLine();
    }' && convict M5 iv "$MDIR"
mutant M6 ProfileActivity.java 's/sendDaemonMulti("REPORT-ISSUE\\n"/sendDaemon("REPORT-ISSUE\\n"/' && convict M6 i "$MDIR"
mutant M7 ProfileActivity.java '/sendDaemon("REPORT-ISSUE\\n" + reportRequestJson(noteText, false)/d' && convict M7 v "$MDIR"
mutant M8 ChooserActivity.java 's/DaemonSocket\.roundTripLines("GET-MEDIA-STATUS\\n"/DaemonSocket.roundTrip("GET-MEDIA-STATUS\\n"/' && convict M8 i "$MDIR"
# NWP-20261227-05, rule vi: a new TryLock sender nobody classified; a BUSY_READERS pin that sends nothing; a main.go
# whose TryLock if the parse cannot find (a copy of main.go, never the real one).
plant V1 GateAlarmActivity.java '    void v1Pin() { DaemonSocket.roundTrip("SET-PIN\n1234\n", 5000); }' && convict V1 vi "$MDIR"
V2D=$(mktemp -d -p "$W") && cp "$SRC"/*.java "$V2D"/ && \
  BUSY_READERS="$BUSY_READERS
GateAlarmActivity:onCreate copy # sends nothing" convict V2 v "$V2D"
# RF-001/RF-002 (review of NWP-20261227-05): an unlisted NFC sender of a TryLock verb; a BUSY_READERS class word
# that is not copy / retry / ignored-safe; a File:method listed twice.
plant V4 GateAlarmActivity.java '    void v4Nfc(android.app.Activity a) { NfcFido2.run(a, "FIDO2-NFC-ENROLL-FINISH\n", (ok, d) -> {}); }' && convict V4 vi "$MDIR"
V5B=${BUSY_READERS/ProfileActivity:addCreditsScreen retry/ProfileActivity:addCreditsScreen invalid}
if [ "$V5B" = "$BUSY_READERS" ]; then bad "V5: mutant changed nothing"; else BUSY_READERS=$V5B convict V5 vi "$SRC"; fi
BUSY_READERS="$BUSY_READERS
ProfileActivity:doBackup copy # listed twice" convict V6 vi "$SRC"
V3M=$(mktemp -p "$W") && sed 's/if !sessionMu\.TryLock() {/if !sessionMu.tryLockNamed() {/' "$MAIN_GO" > "$V3M"
if cmp -s "$MAIN_GO" "$V3M"; then bad "V3: mutant changed nothing"; else convict V3 vi-control "$SRC" "$V3M"; fi

if [ "$FAILS" -ne 0 ]; then echo "FAIL: $FAILS mutant check(s) failed"; exit 1; fi
echo "OK: all mutants convicted"
