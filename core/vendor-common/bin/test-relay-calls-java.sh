#!/usr/bin/env bash
# test-relay-calls-java.sh [--mutate] -- the Profile app's Settings > Calls screen, the call relay's profile switch,
# run under javac (NWP-20261217-11).
#
# WHY THIS IS COMMITTED. docs/call-relay.md 6.2a gives each profile one switch per SIM it owns, in the vault, roaming,
# default off, shown in Profile > Calls only while the profile is signed in on the phone that holds the SIM. The agent
# verbs are NWP-20261214-02's (core/agent/relay_pair.go): RELAY-STATUS lists the SIMs ("OK", then
# "<iccid> on|off <label_b64>"), RELAY-PAIR turns one on (its endpoint line the relay app's push endpoint since
# NWP-20261220-18, below; empty while it has stored none), RELAY-OFF turns one off. All three block, so none may run on the UI thread.
#
# The CASES compile RelayCalls.java and SettingsRows.java unchanged with core/chooser/tests/relay-calls/
# RelayCallsCases.java:
#   CASE R1-*  an OK reply with two SIMs gives two rows with their states and labels
#   CASE R2-*  OFF, BUSY, DENIED, ERR-NOTSTORED, ERR, "", null ... give no rows and shows() false
#   CASE R3-*  a two-field (old) line, a state "maybe", an empty state and a four-field line are skipped
#   CASE R4-*  "-" and an undecodable label give a row with a null label
#   CASE R5-*  toggled: OK and OK UNCHANGED are DONE
#   CASE R6-*  toggled: ERR-NOTOWNER, ERR-OFF, BUSY, ERR, "", null ... are REVERT
#   CASE R7-* / R8-*  SettingsRows.calls is false for LOCAL, offline, unknown and no name; true for stored online
# The PINS (comments stripped, string literals kept) hold the wiring in ProfileActivity:
#   PIN calls-row     showSettings adds "Calls" once, directly inside if (SettingsRows.calls(st, offline, hasName)),
#                     as the last Preferences row; it opens openRelayCalls. Its one value is the count when
#                     RelayCalls.shows(relayRows), else none and probeRelayCalls runs (NWP-20261205-19
#                     re-anchored this to NWP-20261204-31: before it, the row itself waited on RelayCalls.shows)
#   PIN background    every "RELAY-STATUS\n", RelayCalls.pairFrame( and "RELAY-OFF\n" frame sits inside a new
#                     Thread(() -> {..}) body, each RELAY-STATUS read is DaemonSocket.roundTripLines(.., LONG_MS),
#                     and the probe and openRelayCalls parse their reply with RelayCalls.parse
#   PIN endpoint      the one RELAY-PAIR frame is RelayCalls.pairFrame(r.iccid, RelayHandoffReceiver.storedEndpoint(..)),
#                     read inside that Thread body; no "RELAY-PAIR\n" literal is left (NWP-20261220-18 changed this pin:
#                     before it, the pin held an EMPTY endpoint line)
#   PIN revert        a REVERT answer puts the switch back without its listener, shows the failure line and re-reads
#                     RELAY-STATUS; the failure sentence is an existing one, reused verbatim
#   PIN screen        the Calls screen's title, the switch's words, the "SIM" fallback, its Back to Settings, the
#                     switch set before its listener, and no log line naming a SIM, a label or a row; openRelayCalls
#                     draws that screen until RELAY-STATUS answers and drops a late answer (NWP-20261205-19; how long
#                     it asks is PIN calls-wait's since NWP-20270101-13: before, it asked at most four times)
#   PIN busy-reads    probeRelayCalls, rereadRelayCalls and sessionSimRow read RELAY-STATUS only inside one
#                     RelayCalls.untilNotBusy call, 4 asks 2000 ms apart, the interrupt flag kept, the whole last reply
#                     parsed after it; the probe logs the last reply's class and the asks; the re-read redraws once,
#                     after its asks (NWP-20261227-05: before it, one BUSY hid the Calls row, emptied the SIM line's
#                     labels and put the failure line on the Calls screen)
# Every case and pin fails against the tree before this slice (no RelayCalls, no calls rule, no Calls screen).
#
# NWP-20261128-67 (call relay R4a, the chooser hand-off on phone A) adds RELAY-RING / RELAY-RING-CANCEL
# (core/agent/relay_ring_verb.go, NWP-20261218-09):
#   CASE R9-*   ringFrame: five argument lines, the number's separators dropped, the other-call and emergency bits
#   CASE R10-*  a number that cannot go on the wire (letters, a CR or LF, past 64) is sent EMPTY: the frame keeps
#               exactly its five lines and the call still rings, with no number
#   CASE R11-*  no SIM to look up (empty, a space, a newline, a ';', past 32) or a negative user -> no request
#   CASE R12-*  ringReply: "OK ring <id> <id> n/m" gives the call id; every refusal class, ERR-OFF, DENIED, ERR and ""
#               their word; any other shape (an uppercase or short id, n > m, an extra field ...) is "unknown"
#   CASE R13-*  cancelFrame takes only a 32-lowercase-hex id; cancelReply's words
# and pins on NowhereInCallService and RelayRing:
#   PIN offer      adoptIncoming calls offerRelay(call) right after the Recorder's registerCallback, once; offerRelay
#                  passes ActivityManager.getCurrentUser() and otherCallUp, which skips the call itself and a call on
#                  its way out, and registers relayEnds
#   PIN end        relayEnds ends the ring only for RelayRing.endsRing(state), which is ACTIVE, DISCONNECTING and
#                  DISCONNECTED; onCallRemoved removes the call's ring and ends it (the backstop)
#   PIN once       end() returns when ended, sets ended under the lock, and ring() cancels when end() came first
#   PIN thread     both daemon round trips run inside a new Thread body: offer starts ring() on one, cancel has its own
#   PIN rules      ring() builds the frame with RelayCalls.ringFrame from resolveSubIccid, numberOf and
#                  emergencyExemption(app, d) != null (docs/call-relay.md 8.5), and reads replies only through
#                  RelayCalls.ringReply / cancelReply with DaemonReadCap.forRequest
#   PIN log        RelayRing's log lines carry only RelayCalls.logWords(..) or a literal: no frame, reply, id, number or SIM
#
# NWP-20261220-18 (call relay R4b, the session chooser's half: the relay app reaches RELAY-STATUS / RELAY-OPEN only
# through the chooser, because the daemon socket admits only the chooser) adds:
#   CASE R14-*  endpointOk as relayEndpointOK (core/agent/relay_pair.go): "" and https:// up to 1024 UTF-8 bytes taken;
#               http, the bare prefix, a space, '|', every Go white space, a control, U+FFFD, a lone surrogate, 1025
#               bytes and null refused; a supplementary character (U+1D800, a surrogate PAIR) taken, as Go takes it
#   CASE R15-*  openFrame: only canonical NO_WRAP base64 of exactly 572 bytes; 571, 573, wrapped, a newline, the URL
#               alphabet, bad padding and a non-canonical last character give no frame
#   CASE R16-*  (gone with stateWord, NWP-20261227-11: RELAY_STATE answers from RELAY-HERE, CASE H1-*)
#   CASE R17-*  pairFrame: a valid endpoint on its line (U+1D800 included), else the line is empty
#   CASE R18-*  within: the caller does not wait; ONE answer, the refusal at the deadline when a slow connect then a
#               slow read outlast it (scaled down: 150 + 600 ms against 300 ms), never a second (late) answer; a fast
#               work's answer; a work that throws or returns null gives the refusal
# and pins on RelayHandoffReceiver, ChooserActivity and the manifest:
#   PIN handoff-manifest  one RELAY permission, signature level; one RelayHandoffReceiver, exported only behind it,
#                         with no intent filter
#   PIN handoff-gate      an unknown action answers "" and user 0 answers its refusal, both before goAsync and before
#                         any socket or preference call: user 0 sends nothing
#   PIN handoff-thread    answer() runs once, handed to RelayCalls.within right after goAsync() with the refusal and
#                         DEADLINE_MS (at most 8 s, the whole hand-off), and the result is set and the broadcast
#                         finished only in within's one answer; the receiver starts no thread of its own but the
#                         re-pair's (NWP-20261221-05); the round trips and the preference write are reached only through
#                         answer() and repair()
#   PIN handoff-rules     RELAY-HERE through hereWord (NWP-20261227-11; it was RELAY-STATUS's stateWord); RELAY-OPEN only through openFrame; the read
#                         cap at most 8 s; the endpoint stored only when endpointOk, with commit(); the contract's names
#   PIN handoff-log       every log line is a literal, or a literal and an exception's class name
#   PIN provision         provisionRoamedApps names com.nowhere.relay once, looks it up and install-existings it
#
# NWP-20261221-05 (call relay R4b, the endpoint re-send: a relay app endpoint that changes inside a session on phone A
# re-pairs every pairing RELAY-STATUS lists on) adds:
#   CASE R19-*  rotated: a first endpoint ("" or null stored, the sign-in case), a cleared or null one, an unchanged one
#               and one endpointOk refuses are not rotations; only a valid endpoint that differs from a stored one is
#   CASE R20-*  onSims: the ICCIDs of the rows that are on, in order; none for OFF or null
#   PIN handoff-rotate         store() reads the stored endpoint before the write and asks RelayCalls.rotated(old,
#                              endpoint) only after e.commit() returned true; the re-pair starts from there only
#   PIN handoff-repair-thread  repair() runs only on repairLater's own new Thread, never inside within's work; it reads
#                              RELAY-STATUS through roundTripLines with LONG_MS and sends one RelayCalls.pairFrame per
#                              onSims entry, each reply read through toggled
#   PIN handoff-log            (extended) the re-pair's one line, in repair()'s finally, holds two counts only
# A RELAY-PAIR mints a new device key and re-seals the vault entry (core/agent/relay_pair.go): what a rotation does
# on a device is not proven here; the merger's lynx session covers it.
#
# NWP-20261223-04 (call relay R5a, phone A's carrier leg: the chooser keeps the Call, and the relay app's
# ChooserCarrierLeg answers, hangs up and plays DTMF through RelayCarrierHost over the RELAY signature permission,
# docs/call-relay.md 6.1, 6.4) compiles RelayCarrierWire.java unchanged with the cases and adds:
#   CASE R21-*  wireState: ACTIVE is UP, DISCONNECTED is ENDED; RINGING, DIALING, HOLDING, NEW, CONNECTING and
#               DISCONNECTING are PENDING; the wire codes are the contract's fixed numbers
#   CASE R22-*  digitOk / digitArgOk: 0-9 * # A-D only; an int past a char is refused, never narrowed
#   CASE R23-*  hangUpOnClientDeath: the whole truth table, true only for an answered call that has not ended
# and pins on RelayCarrierHost, NowhereInCallService, RelayRing and the manifest:
#   PIN carrier-manifest  one RelayCarrierHost <service>, exported only behind the RELAY permission, no intent filter
#   PIN carrier-user0     onBind opens with the refusal outside user 0 (null), and checks the id with RelayCalls.isId
#   PIN carrier-answer    ANSWER marks answeredForRelay, then answer(VideoProfile.STATE_AUDIO_ONLY), the one answer(;
#                         a bad digit, a missing replyTo and a second client do nothing; an unknown id gets ENDED; the
#                         first message claims the call and sends its state before any Call operation
#   PIN carrier-death     claim links to the client's death before it is the client and stops when the link fails;
#                         the death posts clientDied, which acts only for the current client and disconnect()s under
#                         hangUpOnClientDeath
#   PIN carrier-registry  register / unregister are main-looper only and the registry's only writers; only
#                         NowhereInCallService calls them (every chooser source is read): register once, in holdForRelay,
#                         reached only from the ring's id listener posted to the main looper, and only while the ring is
#                         still the call's; unregister beside ring.end() in onCallRemoved; RelayRing calls the listener
#                         once, on its not-ended path, decided under the lock that stores the id; callId() is synchronized
#   PIN carrier-log       no RelayCarrierHost log line names number, call, callId, iccid, digit, id, arg or from
# (PIN offer and PIN thread changed with it: RelayRing.offer takes the id listener.)
#
# NWP-20261224-11 (call relay: a phone B's endpoint rotation, chooser half; docs/product-decisions.md, 2026-12-01,
# answer 1: phone B keeps its endpoint in the vault, phone A's session chooser re-pairs from it at sign-in) adds:
#   CASE R24-*  endpointFrame: "RELAY-ENDPOINT\n<ep>\n" only for a non-empty endpoint endpointOk takes; "", http://, a
#               newline and null give no frame
#   CASE R25-*  endpointGetReply: the endpoint for "OK <canonical padded standard base64>" of one endpointOk takes; ""
#               for exactly "OK -"; null for ERR-OFF, BUSY, ERR, "", null, "OK", "OK  x", the URL alphabet, unpadded or
#               non-canonical base64, a decoded http:// endpoint, one with a newline, an empty one and bad UTF-8
#   CASE R26-*  untilNotBusy: BUSY, BUSY, OK -> OK after 3 calls and 2 sleeps; five BUSY with 3 attempts -> BUSY after
#               3 calls and 2 sleeps; ERR (and a lowercase busy, and null) -> 1 call, no sleep
# and pins on RelayHandoffReceiver and CredentialService:
#   PIN handoff-keep   store() starts repairLater(endpoint, RelayCalls.rotated(old, endpoint)) only after
#                      if (!e.commit()) return "bad"; and only for a non-empty endpoint; repairLater's one thread sends
#                      RelayCalls.endpointFrame through untilNotBusy (3 asks, 2 s apart) before it calls repair, and
#                      calls repair only when rotated; the receiver starts no second thread
#   PIN signin         repairAtSignIn's user-0 return comes before any DaemonSocket call; RELAY-ENDPOINT-GET (10 asks,
#                      3 s apart) is read only through endpointGetReply; repair is reached only for a non-empty endpoint;
#                      its log lines are literals naming one fixed word
#   PIN signin-call    CredentialService's smsrole thread calls RelayHandoffReceiver.repairAtSignIn(this) once, after
#                      DefaultRoleRoam.applyAtSignIn, in its own try / catch (Throwable), before finishUnit(); no other
#                      chooser source calls it
#   PIN repair-busy    repair()'s RELAY-STATUS (the whole multi-line reply kept) and each RELAY-PAIR go through
#                      untilNotBusy: before it a BUSY RELAY-STATUS read as no SIM and a BUSY RELAY-PAIR as not re-sent
# (PIN handoff-thread, handoff-rotate and handoff-repair-thread changed with it: the round trips are six, repairLater
# takes the rotated flag, and repair() has two callers, repairLater's thread and repairAtSignIn.) What a two-phone run
# does -- a ring reaching phone B after its endpoint rotated, and an unchanged sign-in minting no device key -- is not
# proven here; the merger's two-phone run covers it.
#
# NWP-20261227-11 (docs/product-decisions.md, 2026-12-07: the call relay rings one address per profile, and a phone can
# be set not to ring; core/agent/relay_pair.go's RELAY-HERE and RELAY-PUSH) adds:
#   CASE H1-*  hereWord: "OK on <b64>" of one registration -> "on <b64>", "OK on -" -> "on -"; OK own, OK off, OK none
#              and ERR-OFF -> "off"; BUSY, ERR, "", null, a bad or non-canonical blob and every other line -> "unknown",
#              never "off"
#   CASE H2-*  pushFrame: exactly "RELAY-PUSH\n<blob>\n<prior>\n" for a blob pushOk takes ('|' in the endpoint, a 65-char
#              token, a missing field, a newline ... refused) and a prior "-" or a token; else no frame
#   CASE H3-*  pushReply: the KEPT registration's base64 (another phone's too), "own" for OK OWN, "bad" for the rest
#   PIN handoff-push  state() and push() alone send RELAY-HERE and RELAY-PUSH, on the receiver's worker only; push() is
#                     pushReply of pushFrame, "bad" with no socket; RELAY-STATUS is left only in repair()
# (PIN handoff-gate, handoff-thread and handoff-rules changed with it: a fourth action RELAY_PUSH whose refusal is "bad",
# answer() takes its two extras, push() is the seventh round trip, state() reads RELAY-HERE. M26 re-aimed at hereWord.)
# What a phone does with the answers -- the relay app adopting the kept registration -- is RELAYVb/c's and the merger's
# two-phone run's.
#
# NWP-20261227-15 (call relay R5b, phone B's answer and hang-up: the relay app asks the session chooser, which sends
# core/agent/relay_verbs.go's RELAY-ACCEPT, RELAY-OUTCOME (role b) and RELAY-HANGUP) adds:
#   CASE F1-*  acceptFrame, outcomeFrame and hangupFrame for a 32-lowercase-hex id; no frame for 31 characters, an
#              uppercase id, "", null, 33 characters, a non-hex character, a newline and a mixed-case id
#   CASE F2-*  acceptWord: exactly OK sent is "sent"; outcomeWord: "OK <phone B class>" is the class, exactly OK - is
#              "-"; hangupWord: exactly OK or OK UNCHANGED is "ok"; every other reply, BUSY, ERR, "", null, a phone
#              A class and an invented one are "none" / "unknown" / "none"
#   PIN handoff-r5b   the three action names, the "call" extra read before goAsync, and each helper exactly: its
#                     RelayCalls frame, its refusal word for a refused id, the capped read, its RelayCalls word map
# (PIN handoff-gate, handoff-thread changed with it: refusal covers seven actions with RELAY_PUSH, answer() takes the
# call and names each action, an unknown one answers "" and sends nothing, and the round trips are ten with push().)
# Mutants M78..M83.
#
# NWP-20261228-11 (docs/call-relay.md 6.2: Profile > Calls' "Don't ring here" switch, on a phone that is not the SIM's
# own while the relay is set up; core/agent/relay_pair.go's RELAY-HERE and RELAY-HERE-SET) adds:
#   CASE H4-*  hereSwitch: OK off -> TRUE (shown, on); OK on - and an OK on <b64> hereWord takes -> FALSE (shown, off);
#              OK own, OK none, ERR-OFF, ERR, ERR-NOSESSION, DENIED, BUSY, "", null and an OK on with junk -> null (no
#              switch); H4-agree-* holds it to hereWord's own reading of every "OK on" line
#   CASE H5-*  hereSetFrame(true) is exactly "RELAY-HERE-SET\noff\n" (the agent's word is the ringing state),
#              hereSetFrame(false) "RELAY-HERE-SET\non\n"; toggled("OK OWN") is REVERT
#   PIN here-background  every "RELAY-HERE\n" read and the one RelayCalls.hereSetFrame send sit inside a new Thread body
#                        and outside any runOnUiThread body; the read is hereSwitch(untilNotBusy(() ->
#                        DaemonSocket.roundTrip(.., LONG_MS), 4, .., 2000)), once each in openRelayCalls and
#                        rereadRelayHere, after RELAY-STATUS; never roundTripLines (RELAY-HERE is one line)
#   PIN here-screen      the two new strings, the switch set from dontRing before its listener, RELAY_FAILED reused,
#                        the REVERT; the screen's RELAY_FAILED and openRelayCalls' "no SIM" line only when here == null;
#                        the row after the SIM rows; rereadRelayCalls hands its re-read to rereadRelayHere
#   PIN here-nudge       the STATE_RETRY broadcast is explicit (setClassName to com.nowhere.relay's StartReceiver), under
#                        if ("OK".equals(reply)) only, inside a try / catch, on the row's worker thread
#   PIN here-log         relayHereRow's log line names only off, t and nudged outside its literals
# (PIN revert, screen and busy-reads changed with it: showRelayCalls takes here, and the SIM rows' re-read is
# rereadRelayHere's, which asks untilNotBusy twice.) Mutants M84..M90 and the control C6. What a handset does -- a phone B
# with the switch on not ringing for phone A's SIM, and ringing again with it off -- is the merger's two-phone run.
#
# NWP-20270101-13 (backlog row "Profile > Calls says "Couldn't check this right now" while a sign-in's Auto sweep
# holds the session lock, and turning the Calls switch on then makes no pairing"): the five relay verbs the Calls screen
# sends are in the agent's TryLock set and answer BUSY while a sweep holds sessionMu. The screen now waits the lock
# out, and a switch change made during it is held and sent once it is free. Compiles CallsWait.java unchanged with the
# cases and adds:
#   CASE W0      GAP_MS 2000, MAX_BUSY 900 (30 minutes), MAX_EMPTY 4
#   CASE W1-*    untilFree: BUSY, BUSY, OK -> OK after 3 calls and 2 sleeps, onFirstBusy once
#   CASE W2-*    900 BUSY -> BUSY after 900 calls and 899 sleeps (the fake answers STOP past 5000 asks, so a mutant
#                that ignores a limit ends and fails, never hangs)
#   CASE W3-*    "" or null four times -> "" after 4 calls, no onFirstBusy; mixed "" and BUSY stop at the 4th empty;
#                "", "", OK -> OK
#   CASE W4-*    wanted false after the 2nd ask -> null, no 3rd call; wanted turned false during a sleep -> null
#   CASE W5-*    a first OK, a refusal or a lowercase busy -> returned at once, no sleep; the first ask is unconditional
#   CASE W6-*    hold, hold, release -> held() 1; a release in a finally after a call that threw -> 0
#   CASE W7      a BUSY on the last allowed ask -> returned, onFirstBusy once, no sleep
#   PIN calls-wait  openRelayCalls reads RELAY-STATUS and RELAY-HERE only through CallsWait.untilFree, 2000 ms apart,
#                   MAX_BUSY and MAX_EMPTY, off the UI thread; wanted asks the UI thread relayCallsLive(gen) through a
#                   FutureTask; the first BUSY shows WAIT_CHECK only while the screen is shown; each supplier answers
#                   BUSY without asking while CallsWait.held() > 0; a null (the screen left) draws nothing; RELAY-HERE
#                   is not read after a last BUSY. relayCallsRow and relayHereRow send through CallsWait.untilFree with
#                   wanted = !SignOutGate.begun() (never relayCallsLive: the change is sent even when the screen was
#                   left), between CallsWait.hold() and CallsWait.release() in a finally, off the UI thread; a null
#                   draws nothing; each row's WAIT_SET line starts GONE, is shown only while the screen is, and is
#                   hidden on the final reply; the two sentences are exact; no log line names a reply
# (PIN screen, revert, here-background changed with it: openRelayCalls has no four-ask loop, the toggles read their
# reply from untilFree, and openRelayCalls' RELAY-HERE read is hereSwitch(CallsWait.untilFree(..)).) Mutants MW1..MW5 on
# CallsWait, M91..M99 on ProfileActivity and the control C7. What a handset does during a real sweep is the merger's
# follow-up (the row's CLOSES WHEN).
#
# What it does NOT prove: the screen on a handset (the chooser cannot be compiled off the build host). The merger turns
# the switch on in Settings > Calls on lynx and reads RELAY-STATUS back. Nor that Telecom delivers the states relayEnds
# waits for, or that a ring leaves phone A within the 3-second budget: that is the hands-on lynx session R4a was kept for
# (docs/call-relay.md 14, R4).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-relay-calls-java.sh            # the cases and the pins
#   bash test-relay-calls-java.sh --mutate   # ... plus broken copies that must each FAIL by their named check
# RELAY_CALLS=<file> / SETTINGS_ROWS=<file> / PROFILE_ACTIVITY=<file> / IN_CALL=<file> / RELAY_RING=<file> /
# RELAY_HANDOFF=<file> / CHOOSER_ACTIVITY=<file> / MANIFEST=<file> / RELAY_CARRIER_HOST=<file> /
# RELAY_CARRIER_WIRE=<file> / CREDENTIAL_SERVICE=<file> / CALLS_WAIT=<file> point the suite at other copies.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
RC="${RELAY_CALLS:-$SRC/RelayCalls.java}"
SR="${SETTINGS_ROWS:-$SRC/SettingsRows.java}"
PA="${PROFILE_ACTIVITY:-$SRC/ProfileActivity.java}"
IC="${IN_CALL:-$SRC/NowhereInCallService.java}"
RR="${RELAY_RING:-$SRC/RelayRing.java}"
HR="${RELAY_HANDOFF:-$SRC/RelayHandoffReceiver.java}"
CA="${CHOOSER_ACTIVITY:-$SRC/ChooserActivity.java}"
MF="${MANIFEST:-$root/core/chooser/AndroidManifest.xml}"
CH="${RELAY_CARRIER_HOST:-$SRC/RelayCarrierHost.java}"
CW="${RELAY_CARRIER_WIRE:-$SRC/RelayCarrierWire.java}"
CS="${CREDENTIAL_SERVICE:-$SRC/CredentialService.java}"
WT="${CALLS_WAIT:-$SRC/CallsWait.java}"
CASES="$root/core/chooser/tests/relay-calls/RelayCallsCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: this suite needs python3" >&2; exit 2; }
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
[ -f "$PA" ] || { echo "FAIL: missing $PA" >&2; exit 2; }

cat > "$W/pins.py" <<'PYEOF'
import re, sys

def lit_end(src, i):
    c = src[i]; j = i + 1
    while j < len(src) and src[j] != c:
        j += 2 if src[j] == '\\' else 1
    return j + 1

def strip(src):
    """Comments out, string and char literals kept verbatim."""
    out = []; i = 0; n = len(src)
    while i < n:
        d = src[i:i+2]
        if d == '//':
            while i < n and src[i] != '\n': i += 1
        elif d == '/*':
            j = src.find('*/', i + 2); i = n if j < 0 else j + 2; out.append(' ')
        elif src[i] in '"\'':
            e = lit_end(src, i); out.append(src[i:e]); i = e
        else:
            out.append(src[i]); i += 1
    return ''.join(out)

def match(code, i, o, c):
    d = 0; j = i
    while j < len(code):
        ch = code[j]
        if ch in '"\'': j = lit_end(code, j); continue
        if ch == o: d += 1
        elif ch == c:
            d -= 1
            if d == 0: return j
        j += 1
    return -1

def norm(s):
    """Whitespace out, outside string literals only."""
    out = []; i = 0
    while i < len(s):
        if s[i] in '"\'':
            e = lit_end(s, i); out.append(s[i:e]); i = e
        elif s[i].isspace(): i += 1
        else: out.append(s[i]); i += 1
    return ''.join(out)

def method(code, name):
    """The body of the private method `name` (between its braces, normalised), or None."""
    m = re.search(r'private\s+[\w.<>\[\]]+\s+' + name + r'\s*\(', code)
    if not m: return None
    pc = match(code, m.end() - 1, '(', ')')
    if pc < 0: return None
    o = code.find('{', pc); e = match(code, o, '{', '}')
    return None if o < 0 or e < 0 else norm(code[o + 1:e])

def ifs(nb):
    """(condition, start, end) of every `if(...)` span in normalised text: its block or its one statement."""
    res = []
    for m in re.finditer(r'(?<![\w.])if\(', nb):
        po = m.end() - 1; pc = match(nb, po, '(', ')')
        if pc < 0: continue
        k = pc + 1
        if nb[k:k+1] == '{': e = match(nb, k, '{', '}')
        else: e = nb.find(';', k)
        if e > 0: res.append((nb[po+1:pc], k, e))
    return res

def guards(nb, i):
    """The conditions of every if span holding i, innermost first."""
    g = [s for s in ifs(nb) if s[1] <= i <= s[2]]
    return [s[0] for s in sorted(g, key=lambda s: s[2] - s[1])]

def threads(nb):
    """(start, end) of every `new Thread(() -> { ... }` lambda body in normalised text."""
    res = []
    for m in re.finditer(r'newThread\(\(\)->\{', nb):
        o = m.end() - 1; e = match(nb, o, '{', '}')
        if e > 0: res.append((o, e))
    return res

code = strip(open(sys.argv[1], encoding='utf-8').read())
nb = norm(code)
res = {}
def pin(name, fl): res[name] = fl

settings = method(code, 'showSettings')
calls = method(code, 'showRelayCalls')
row = method(code, 'relayCallsRow')
probe = method(code, 'probeRelayCalls')
reread = method(code, 'rereadRelayHere')  # NWP-20261228-11: rereadRelayCalls hands its read to rereadRelayHere
opener = method(code, 'openRelayCalls')  # NWP-20261205-19: the Calls row's tap (NWP-20261204-31)
hrow = method(code, 'relayHereRow')  # NWP-20261228-11: the "Don't ring here" row
sims_reread = method(code, 'rereadRelayCalls')

# calls-row
fl = []
if settings is None: fl.append('showSettings not found')
else:
    # NWP-20261205-19 re-anchored this pin to NWP-20261204-31: the row no longer waits on RELAY-STATUS. It sits directly
    # under SettingsRows.calls and opens openRelayCalls; only its second line waits, under RelayCalls.shows, and the
    # probe runs in that test's else.
    t = 'labels.add("Calls");actions.add(()->openRelayCalls());'
    i = settings.find(t)
    if i < 0 or settings.count('labels.add("Calls");') != 1: fl.append('showSettings does not add the Calls row -> openRelayCalls() once')
    else:
        g = guards(settings, i)
        if not g or g[0] != 'SettingsRows.calls(st,offline,hasName)': fl.append('the Calls row is under if (%s), want SettingsRows.calls(st, offline, hasName)' % (g[0] if g else None))
        mob = settings.find('labels.add("Mobile data, hotspot, location");')
        pref = settings.find('settingsCard(ll,"Preferences",')  # NWP-20261220-13: the card is settingsCard
        if not 0 <= mob < i < pref: fl.append('Calls is not the last Preferences row (net %d, Calls %d, card %d)' % (mob, i, pref))
        t = 'values.add(RelayCalls.shows(relayRows)?SettingsValues.calls(relayOn(relayRows)):null);if(!RelayCalls.shows(relayRows))probeRelayCalls(relayGenNow);'
        j = settings.find(t)
        if j < i or settings.count(t) != 1 or not guards(settings, j) or guards(settings, j)[0] != 'SettingsRows.calls(st,offline,hasName)':
            fl.append('the Calls row\'s line is not counted under RelayCalls.shows(relayRows), else no line and a probe, inside SettingsRows.calls')
        if settings.count('probeRelayCalls(') != 1: fl.append('showSettings probes %d times, want once' % settings.count('probeRelayCalls('))
    if settings.count('SettingsRows.calls(st,offline,hasName)') != 1: fl.append('showSettings does not consult SettingsRows.calls once')
if probe is None: fl.append('probeRelayCalls not found')
else:
    for t in ('if(!RelayCalls.shows(rows))return;',
              'finalbooleanlive=gen==relayGen&&shownTab==ProfileTabs.Tab.SETTINGS&&!loggingOff&&!isFinishing()&&!isDestroyed();',
              'if(!live)return;relayRowsCache=rows;showSettings();'):
        if t not in probe: fl.append('probeRelayCalls lacks %s' % t)
pin('calls-row', fl)

# background
fl = []
spans = threads(nb)
for frame in ('"RELAY-STATUS\\n"', 'RelayCalls.pairFrame(', 'RelayHandoffReceiver.storedEndpoint(', '"RELAY-OFF\\n"'):
    idx = [m.start() for m in re.finditer(re.escape(frame), nb)]
    if not idx: fl.append('no %s frame' % frame)
    for i in idx:
        if not any(o < i < e for o, e in spans): fl.append('a %s frame at %d is not inside a new Thread body' % (frame, i))
# NWP-20261205-19: since NWP-20261204-31 the probe and openRelayCalls keep the raw reply (its first word goes to the log,
# and a BUSY is retried) and parse it on the next line, so the pin holds the read and the parse apart.
st = '"RELAY-STATUS\\n"'
if nb.count(st) != nb.count('DaemonSocket.roundTripLines("RELAY-STATUS\\n",DaemonReadCap.LONG_MS)'):
    fl.append('a RELAY-STATUS read is not DaemonSocket.roundTripLines(.., DaemonReadCap.LONG_MS)')
for nm, b in (('probeRelayCalls', probe), ('openRelayCalls', opener)):
    if b is not None and 'RelayCalls.parse(reply);' not in b: fl.append('%s does not parse its RELAY-STATUS reply with RelayCalls.parse' % nm)
pin('background', fl)

# endpoint
fl = []
if nb.count('"RELAY-PAIR\\n"') != 0: fl.append('%d "RELAY-PAIR\\n" literal(s) in ProfileActivity, want 0: the frame is pairFrame\'s' % nb.count('"RELAY-PAIR\\n"'))
if nb.count('RelayCalls.pairFrame(') != 1: fl.append('%d RelayCalls.pairFrame calls, want 1' % nb.count('RelayCalls.pairFrame('))
if nb.count('RelayCalls.pairFrame(r.iccid,RelayHandoffReceiver.storedEndpoint(getApplicationContext()))') != 1:
    fl.append('the RELAY-PAIR frame is not RelayCalls.pairFrame(r.iccid, RelayHandoffReceiver.storedEndpoint(getApplicationContext()))')
if nb.count('"RELAY-OFF\\n"+r.iccid+"\\n"') != 1: fl.append('the RELAY-OFF frame is not "RELAY-OFF\\n" + r.iccid + "\\n"')
pin('endpoint', fl)

# revert
fl = []
SENT = '"Couldn\'t check this right now. Go back and try again."'
if 'privatestaticfinalStringRELAY_FAILED=%s;' % SENT not in nb: fl.append('RELAY_FAILED is not the existing failure sentence')
if nb.count(SENT) < 2: fl.append('the failure sentence is not reused: it is in ProfileActivity %d time(s)' % nb.count(SENT))
if row is None: fl.append('relayCallsRow not found')
else:
    if 'finalRelayCalls.Togglet=RelayCalls.toggled(reply);' not in row: fl.append('the switch does not read its reply through RelayCalls.toggled')
    t = 'if(t==RelayCalls.Toggle.REVERT){hsSetChecked(sw,l[0],!on);fail.setVisibility(android.view.View.VISIBLE);again=r.iccid;}rereadRelayCalls(gen,again);'
    if t not in row: fl.append('a REVERT answer does not put the switch back, show the failure line and re-read')
    if 'if(!relayCallsLive(gen))return;' not in row: fl.append('a late answer is not dropped (relayCallsLive)')
    if 'for(android.widget.Switchs:all)s.setEnabled(false);' not in row: fl.append('a change does not disable the switches')
    if 'fail.setText(RELAY_FAILED);' not in row or 'fail.setVisibility(failed?android.view.View.VISIBLE:android.view.View.GONE);' not in row:
        fl.append('the failure line is not RELAY_FAILED, shown when failed')
if reread is None or 'runOnUiThread(()->{if(relayCallsLive(gen))showRelayCalls(rows,failedIccid,here,failedHere);});' not in reread:
    fl.append('rereadRelayHere does not redraw the live Calls screen from the new rows')
if sims_reread != 'rereadRelayHere(gen,failedIccid,false);':
    fl.append('rereadRelayCalls does not hand its re-read to rereadRelayHere(gen, failedIccid, false)')
pin('revert', fl)

# screen
fl = []
if calls is None: fl.append('showRelayCalls not found')
else:
    for t in ('finalintgen=++relayGen;', 'LinearLayoutll=menuScreen("Calls",null);', 'none.setText(RELAY_FAILED);',
              'finishMenuScreen(ll,this::showSettings);relayCallsView=shownView;'):
        if t not in calls: fl.append('showRelayCalls lacks %s' % t)
if row is not None:
    for t in ('lab.setText(r.label!=null?r.label:"SIM");', 'sub.setText("Ring my other phones for calls to this SIM");'):
        if t not in row: fl.append('relayCallsRow lacks %s' % t)
    c = row.find('sw.setChecked(r.on);'); l = row.find('sw.setOnCheckedChangeListener(l[0]);')
    if not 0 <= c < l: fl.append('the switch is not set from r.on before its listener')
# NWP-20261205-19: openRelayCalls, the row's tap, is the Calls screen until RELAY-STATUS answers: its own gen, the same
# title and Back, a late answer dropped, at most four reads while the answer is BUSY or empty, and the rows drawn by
# showRelayCalls.
if opener is None: fl.append('openRelayCalls not found')
else:
    for t in ('finalintgen=++relayGen;', 'LinearLayoutll=menuScreen("Calls",null);',
              'finishMenuScreen(ll,this::showSettings);relayCallsView=shownView;',
              'if(!relayCallsLive(gen))return;', 'showRelayCalls(rows,null,here);'):
        if t not in opener: fl.append('openRelayCalls lacks %s' % t)
for name, b in (('showSettings', settings), ('probeRelayCalls', probe), ('showRelayCalls', calls), ('relayCallsRow', row), ('rereadRelayHere', reread), ('openRelayCalls', opener)):
    for m in re.finditer(r'Log\.\w\((.*?)\);', b or ''):
        if re.search(r'iccid|label|rows|relayRows|\br\b|r\.', m.group(1)): fl.append('%s logs %s' % (name, m.group(1)))
pin('screen', fl)

# busy-reads (NWP-20261227-05): the Settings probe, the Calls screen's re-read and the session SIM line read
# RELAY-STATUS only inside one RelayCalls.untilNotBusy call, 4 asks 2000 ms apart, with a pause that keeps the interrupt
# flag; the whole last reply is kept and parsed after it. The re-read redraws once, after its asks.
PAUSE = ',4,ms->{try{Thread.sleep(ms);}catch(InterruptedExceptione){Thread.currentThread().interrupt();}},2000)'
KEEP = ('java.util.List<String>got=DaemonSocket.roundTripLines("RELAY-STATUS\\n",DaemonReadCap.LONG_MS);'
        'last.set(got==null?java.util.Collections.<String>emptyList():got);returngot==null||got.isEmpty()?"":got.get(0);}')
fl = []
for name, b, after in (('probeRelayCalls', probe, 'finaljava.util.List<String>reply=last.get();finaljava.util.List<RelayCalls.Row>rows=RelayCalls.parse(reply);'),
                       ('rereadRelayHere', reread, 'finaljava.util.List<RelayCalls.Row>rows=RelayCalls.parse(last.get());'),
                       ('sessionSimRow', method(code, 'sessionSimRow'), 'finaljava.util.List<RelayCalls.Row>rows=RelayCalls.parse(last.get());')):
    if b is None: fl.append('%s not found' % name); continue
    # NWP-20261228-11: rereadRelayHere asks untilNotBusy twice, RELAY-STATUS first and then RELAY-HERE (PIN
    # here-background); the span checked here is the RELAY-STATUS one, the first.
    u = b.find('RelayCalls.untilNotBusy(')
    e = match(b, u + len('RelayCalls.untilNotBusy'), '(', ')') if u >= 0 else -1
    span = b[u:e + 1] if e > 0 else ''
    st = b.find('"RELAY-STATUS\\n"')
    if b.count('"RELAY-STATUS\\n"') != 1 or not (u < st < e): fl.append('%s reads RELAY-STATUS outside RelayCalls.untilNotBusy' % name)
    want = 2 if name == 'rereadRelayHere' else 1
    if b.count('RelayCalls.untilNotBusy(') != want: fl.append('%s calls untilNotBusy %d time(s), want %d' % (name, b.count('RelayCalls.untilNotBusy('), want))
    if not span.endswith(PAUSE): fl.append('%s does not ask 4 times 2000 ms apart with a pause that keeps the interrupt flag' % name)
    if KEEP not in span: fl.append('%s does not keep the whole last reply and give untilNotBusy its first line' % name)
    if b.find(after) <= e: fl.append('%s does not parse the last reply after its asks' % name)
    if 'roundTripLines' in b.replace(span, ''): fl.append('%s reads the daemon outside untilNotBusy' % name)
if probe is not None:
    if 'RelayCalls.untilNotBusy(()->{asks[0]++;' not in probe: fl.append('probeRelayCalls does not count its asks')
    if 'Log.i("NowhereChooser","relay calls probe: "+relayReplyClass(reply)+" after "+asks[0]+" ask(s)"+" (NWP-20261204-31)");' not in probe:
        fl.append('the probe log line is not the last reply\'s class and the asks')
if reread is not None:
    u = reread.find('RelayCalls.untilNotBusy(')
    if reread.count('showRelayCalls(') != 1 or not 0 <= u < reread.find('showRelayCalls('):
        fl.append('rereadRelayHere does not call showRelayCalls once, after its asks')
pin('busy-reads', fl)

# ---- NWP-20261228-11: Profile > Calls' "Don't ring here" switch (docs/call-relay.md 6.2) ----
HERE_READ = ('RelayCalls.hereSwitch(RelayCalls.untilNotBusy(()->DaemonSocket.roundTrip("RELAY-HERE\\n",DaemonReadCap.LONG_MS)'
             + PAUSE + ')')
# NWP-20270101-13: openRelayCalls' RELAY-HERE read waits out a held lock (PIN calls-wait).
WAIT_ARGS = ',CallsWait::pause,CallsWait.GAP_MS,CallsWait.MAX_BUSY,CallsWait.MAX_EMPTY)'
HERE_READ_OPEN = ('RelayCalls.hereSwitch(CallsWait.untilFree(()->CallsWait.held()>0?"BUSY"'
                  ':DaemonSocket.roundTrip("RELAY-HERE\\n",DaemonReadCap.LONG_MS),shown,waiting' + WAIT_ARGS + ')')
# here-background: every RELAY-HERE read and every RELAY-HERE-SET send runs on a new Thread; the read is the one-line
# roundTrip (RELAY-HERE is not multi-line) with LONG_MS inside untilNotBusy, 4 asks 2000 ms apart, through hereSwitch.
fl = []
spans = threads(nb)
ui = []  # a runOnUiThread(() -> {..}) body inside a Thread body is the UI thread again
for m in re.finditer(r'runOnUiThread\(\(\)->\{', nb):
    o = m.end() - 1; e = match(nb, o, '{', '}')
    if e > 0: ui.append((o, e))
for frame in ('"RELAY-HERE\\n"', 'RelayCalls.hereSetFrame('):
    idx = [m.start() for m in re.finditer(re.escape(frame), nb)]
    if not idx: fl.append('no %s in ProfileActivity' % frame)
    for i in idx:
        if not any(o < i < e for o, e in spans): fl.append('a %s at %d is not inside a new Thread body' % (frame, i))
        if any(o < i < e for o, e in ui): fl.append('a %s at %d is inside a runOnUiThread body' % (frame, i))
if nb.count('"RELAY-HERE\\n"') != nb.count(HERE_READ) + nb.count(HERE_READ_OPEN):
    fl.append('a RELAY-HERE read is not RelayCalls.hereSwitch(RelayCalls.untilNotBusy(() -> DaemonSocket.roundTrip(.., LONG_MS), 4, .., 2000))'
              ' or openRelayCalls\' hereSwitch(CallsWait.untilFree(..))')
# NWP-20270101-13: openRelayCalls reads RELAY-HERE through CallsWait.untilFree (PIN calls-wait), rereadRelayHere as before.
for nm, b, want in (('openRelayCalls', opener, HERE_READ_OPEN), ('rereadRelayHere', reread, HERE_READ)):
    if b is None or b.count(want) != 1 or b.count('"RELAY-HERE\\n"') != 1:
        fl.append('%s does not read RELAY-HERE once through hereSwitch and %s' % (nm, 'CallsWait.untilFree' if b is opener else 'untilNotBusy'))
    elif b.find(want) < b.find('"RELAY-STATUS\\n"'): fl.append('%s reads RELAY-HERE before RELAY-STATUS' % nm)
if 'roundTripLines("RELAY-HERE' in nb: fl.append('RELAY-HERE is read with roundTripLines: it is one line')
if nb.count('RelayCalls.hereSetFrame(') != 1 or hrow is None or 'reply=CallsWait.untilFree(()->sendDaemon(RelayCalls.hereSetFrame(off)),' not in hrow:
    fl.append('relayHereRow does not send sendDaemon(RelayCalls.hereSetFrame(off)) once, through CallsWait.untilFree')
if '"RELAY-HERE-SET' in nb: fl.append('a "RELAY-HERE-SET" literal in ProfileActivity: the frame is hereSetFrame\'s')
pin('here-background', fl)

# here-screen: the row's words, the switch set before its listener, RELAY_FAILED reused, the REVERT, the "no SIM" line
# only when hereSwitch gave null, and the screen drawn as before with no switch.
fl = []
if hrow is None: fl.append('relayHereRow not found')
else:
    for t in ('lab.setText("Don\'t ring here");', 'sub.setText("Calls to your other phone\'s SIM won\'t ring this phone");',
              'fail.setText(RELAY_FAILED);', 'fail.setVisibility(failed?android.view.View.VISIBLE:android.view.View.GONE);',
              'for(android.widget.Switchs:all)s.setEnabled(false);', 'if(!relayCallsLive(gen))return;',
              'finalRelayCalls.Toggle t=RelayCalls.toggled(reply);'.replace(' ', ''),
              'if(t==RelayCalls.Toggle.REVERT){hsSetChecked(sw,l[0],!off);fail.setVisibility(android.view.View.VISIBLE);}'
              'rereadRelayHere(gen,null,t==RelayCalls.Toggle.REVERT);'):
        if t not in hrow: fl.append('relayHereRow lacks %s' % t)
    c = hrow.find('sw.setChecked(dontRing);'); l = hrow.find('sw.setOnCheckedChangeListener(l[0]);')
    if not 0 <= c < l: fl.append('the switch is not set from dontRing before its listener')
    if hrow.count('setOnCheckedChangeListener(') != 1: fl.append('relayHereRow sets a listener %d times, want 1' % hrow.count('setOnCheckedChangeListener('))
if calls is not None:
    i = calls.find('none.setText(RELAY_FAILED);')
    g = guards(calls, i) if i >= 0 else []
    if not g or g[0] != '!RelayCalls.shows(rows)&&here==null': fl.append('the Calls screen\'s RELAY_FAILED line is not under if (!RelayCalls.shows(rows) && here == null)')
    t = 'if(here!=null)ll.addView(relayHereRow(here,gen,failedHere,all),newLinearLayout.LayoutParams(MATCH,WRAP));'
    j = calls.find(t); k = calls.find('for(RelayCalls.Rowr:rows){')
    if j < 0 or not 0 <= k < j or calls.find('finishMenuScreen(') < j: fl.append('showRelayCalls does not draw relayHereRow after the SIM rows, only when here != null')
if 'privatevoidshowRelayCalls(finaljava.util.List<RelayCalls.Row>rows,finalStringfailedIccid,finalBooleanhere){showRelayCalls(rows,failedIccid,here,false);}' not in nb:
    fl.append('showRelayCalls(rows, failedIccid, here) does not draw with no "Don\'t ring here" failure line')
if opener is not None:
    t = 'if(ok&&rows.isEmpty()&&here==null){wait.setText("This profile has no SIM on this phone.");return;}showRelayCalls(rows,null,here);'
    if t not in opener: fl.append('openRelayCalls does not say "no SIM" only when hereSwitch gave null, else draw the screen with here')
if nb.count('"Don\'t ring here"') != 1 or nb.count('"Calls to your other phone\'s SIM won\'t ring this phone"') != 1:
    fl.append('the two new strings are not in ProfileActivity once each')
pin('here-screen', fl)

# here-nudge: the relay app's STATE_RETRY is explicit (its StartReceiver), sent only for a reply of exactly "OK" (a write
# landed: not OK UNCHANGED, not a refusal), on the worker, inside a try / catch.
fl = []
NUDGE = ('sendBroadcast(newIntent("com.nowhere.relay.action.STATE_RETRY")'
         '.setClassName("com.nowhere.relay","com.nowhere.relay.push.StartReceiver"));')
if nb.count('com.nowhere.relay.action.STATE_RETRY') != 1: fl.append('STATE_RETRY is named %d times, want 1' % nb.count('com.nowhere.relay.action.STATE_RETRY'))
if hrow is None or NUDGE not in hrow: fl.append('relayHereRow does not send the explicit STATE_RETRY to com.nowhere.relay\'s StartReceiver')
else:
    i = hrow.find(NUDGE)
    g = guards(hrow, i)
    if not g or g[0] != '"OK".equals(reply)': fl.append('the nudge is under if (%s), want "OK".equals(reply)' % (g[0] if g else None))
    tr = [m.start() for m in re.finditer(r'try\{', hrow)]
    inside = False
    for k in tr:
        e = match(hrow, k + 3, '{', '}')
        if k < i < e and hrow[e + 1:e + 7] == 'catch(': inside = True
    if not inside: fl.append('the nudge is not inside a try / catch')
    hs = threads(hrow)
    if not any(o < i < e for o, e in hs): fl.append('the nudge is not on relayHereRow\'s worker thread')
    if hrow.count('sendBroadcast(') != 1: fl.append('relayHereRow broadcasts %d times, want 1' % hrow.count('sendBroadcast('))
pin('here-nudge', fl)

# here-log: no log line of the new code concatenates a reply, a frame, a registration, a label or the profile: outside
# its string literals, a log line of relayHereRow names only off, t and nudged.
fl = []
def lits_out(s):
    out = []; i = 0
    while i < len(s):
        if s[i] in '"\'':
            i = lit_end(s, i); out.append(' ')
        else: out.append(s[i]); i += 1
    return ''.join(out)
for name, b, ok_ids in (('relayHereRow', hrow, {'off', 't', 'nudged'}), ('rereadRelayHere', reread, set())):
    for m in re.finditer(r'Log\.\w\((.*?)\);', b or ''):
        ids = set(re.findall(r'[A-Za-z_]\w*', lits_out(m.group(1))))
        if not ids <= ok_ids: fl.append('%s logs %s' % (name, ', '.join(sorted(ids - ok_ids))))
if hrow is None: fl.append('relayHereRow not found')
elif not re.search(r'Log\.\w\(', hrow): fl.append('relayHereRow logs nothing: its one line says what the switch sent')
if opener is not None:
    for m in re.finditer(r'Log\.\w\((.*?)\);', opener):
        if re.search(r'\bhere\b|reply|first', lits_out(m.group(1))): fl.append('openRelayCalls logs %s' % m.group(1))
pin('here-log', fl)

# ---- NWP-20270101-13: Profile > Calls waits out a held session lock (CallsWait) ----
# calls-wait: the Calls screen's two reads and the two switches' sends go through CallsWait.untilFree only, off the UI
# thread. The screen stops when it is no longer shown (relayCallsLive, asked on the UI thread) and does not read while a
# change is held; a change is sent until the lock is free unless a sign-out began, between hold() and a finally's
# release(). Each row's WAIT_SET line starts GONE.
fl = []
WAIT_CHECK = '"The phone is busy saving or setting up apps. Waiting to check your calls…"'
WAIT_SET = '"The phone is busy saving or setting up apps. Your change will be made when it\'s done."'
for nm, t in (('WAIT_CHECK', WAIT_CHECK), ('WAIT_SET', WAIT_SET)):
    if 'privatestaticfinalString%s=%s;' % (nm, t) not in nb: fl.append('%s is not the sentence %s' % (nm, t))
    if nb.count(t) != 1: fl.append('the %s sentence is in ProfileActivity %d time(s), want 1' % (nm, nb.count(t)))
ui = []
for m in re.finditer(r'runOnUiThread\(\(\)->\{', nb):
    o = m.end() - 1; e = match(nb, o, '{', '}')
    if e > 0: ui.append((o, e))
spans = threads(nb)
for i in [m.start() for m in re.finditer(r'CallsWait\.untilFree\(', nb)]:
    if not any(o < i < e for o, e in spans): fl.append('a CallsWait.untilFree at %d is not inside a new Thread body' % i)
    if any(o < i < e for o, e in ui): fl.append('a CallsWait.untilFree at %d is inside a runOnUiThread body' % i)
if opener is None: fl.append('openRelayCalls not found')
else:
    if opener.count('CallsWait.untilFree(') != 2: fl.append('openRelayCalls asks through CallsWait.untilFree %d time(s), want 2' % opener.count('CallsWait.untilFree('))
    for t in ('RelayCalls.untilNotBusy(', 'Thread.sleep(', 'for(', 'while('):
        if t in opener: fl.append('openRelayCalls still asks outside CallsWait.untilFree (%s)' % t)
    if opener.count('shown,waiting' + WAIT_ARGS) != 2: fl.append('openRelayCalls\' two waits are not (shown, waiting, pause, GAP_MS, MAX_BUSY, MAX_EMPTY)')
    for t in ('finaljava.util.function.BooleanSuppliershown=()->{finaljava.util.concurrent.FutureTask<Boolean>f='
              'newjava.util.concurrent.FutureTask<>(()->relayCallsLive(gen));runOnUiThread(f);try{returnf.get();}',
              'finalRunnablewaiting=()->runOnUiThread(()->{if(relayCallsLive(gen))StatusLine.busy(wait,WAIT_CHECK);});',
              'finalStringfirst=CallsWait.untilFree(()->{asks[0]++;java.util.List<String>got=CallsWait.held()>0?'
              'java.util.Collections.singletonList("BUSY"):DaemonSocket.roundTripLines("RELAY-STATUS\\n",DaemonReadCap.LONG_MS);'
              'last.set(got==null?java.util.Collections.<String>emptyList():got);',
              'returngot==null||got.isEmpty()?"":got.get(0);},shown,waiting' + WAIT_ARGS + ';if(first==null)return;'
              'finaljava.util.List<String>reply=last.get();',
              'finalBooleanhere="BUSY".equals(first)?null:' + HERE_READ_OPEN + ';',
              'Log.i("NowhereChooser","relay calls screen: try "+asks[0]+" "+relayReplyClass(got)+" (NWP-20261204-31)");'):
        if t not in opener: fl.append('openRelayCalls lacks %s' % t)
    if opener.count('CallsWait.held()>0?') != 2: fl.append('openRelayCalls\' two reads do not answer BUSY to themselves while a change is held')
    if opener.count('Log.') != 1: fl.append('openRelayCalls logs %d time(s), want its one per-try line' % opener.count('Log.'))
for nm, b, send, logs in (
        ('relayCallsRow', row, 'reply=CallsWait.untilFree(()->sendDaemon(on?RelayCalls.pairFrame(r.iccid,'
         'RelayHandoffReceiver.storedEndpoint(getApplicationContext())):"RELAY-OFF\\n"+r.iccid+"\\n"),', 2),
        ('relayHereRow', hrow, 'reply=CallsWait.untilFree(()->sendDaemon(RelayCalls.hereSetFrame(off)),', 2)):
    if b is None: fl.append('%s not found' % nm); continue
    if b.count('sendDaemon(') != 1 or b.count('CallsWait.untilFree(') != 1: fl.append('%s does not send once, through CallsWait.untilFree' % nm)
    i = b.find(send)
    if i < 0: fl.append('%s does not send its frame through CallsWait.untilFree(() -> sendDaemon(..))' % nm); continue
    t = ('()->!SignOutGate.begun(),()->runOnUiThread(()->{if(relayCallsLive(gen))waitSet.setVisibility(android.view.View.VISIBLE);})'
         + WAIT_ARGS + ';}finally{CallsWait.release();}if(reply==null){')
    if b.find(t) != i + len(send): fl.append('%s\'s wait is not wanted = !SignOutGate.begun(), WAIT_SET shown while the screen is, then a finally release()' % nm)
    h = b.find('CallsWait.hold();try{' + send)
    if h < 0 or b.count('CallsWait.hold();') != 1: fl.append('%s does not hold() once, right before the try whose finally releases' % nm)
    if b.count('CallsWait.release();') != 1 or b.count('finally{CallsWait.release();}') != 1: fl.append('%s releases outside its finally' % nm)
    if 'relayCallsLive' in b[i:b.find('}finally{', i)].replace('if(relayCallsLive(gen))waitSet', ''):
        fl.append('%s stops a held change when the screen is left (relayCallsLive in its wait)' % nm)
    r0 = b.find('if(reply==null){', i); r1 = b.find('return;}', r0)
    if r0 < 0 or r1 < 0 or 'runOnUiThread' in b[r0:r1] or 'Log.i("NowhereChooser",' not in b[r0:r1]:
        fl.append('%s draws on a null (a sign-out began), or does not log it' % nm)
    if 'if(!relayCallsLive(gen))return;waitSet.setVisibility(android.view.View.GONE);' not in b:
        fl.append('%s does not hide WAIT_SET on the final reply, on the live screen only' % nm)
    for t in ('waitSet.setText(WAIT_SET);', 'waitSet.setVisibility(android.view.View.GONE);box.addView(waitSet,newLinearLayout.LayoutParams(MATCH,WRAP));'):
        if t not in b: fl.append('%s lacks %s (WAIT_SET starts GONE)' % (nm, t))
    if b.find('waitSet.setVisibility(android.view.View.GONE);box.addView(waitSet') > b.find('setOnCheckedChangeListener('):
        fl.append('%s does not draw WAIT_SET GONE before its listener' % nm)
    if b.count('waitSet.setVisibility(android.view.View.VISIBLE);') != 1: fl.append('%s shows WAIT_SET outside its first BUSY' % nm)
    if b.count('Log.') != logs: fl.append('%s logs %d time(s), want %d' % (nm, b.count('Log.'), logs))
    for m in re.finditer(r'Log\.\w\((.*?)\);', b):
        if re.search(r'reply|iccid|label|frame', lits_out(m.group(1))): fl.append('%s logs %s' % (nm, m.group(1)))
pin('calls-wait', fl)

# ---- NWP-20261128-67: the hand-off (call relay R4a) in NowhereInCallService and RelayRing ----
def body_at(nb, sig):
    """The body of the method whose normalised signature (up to its opening brace) is sig, or None."""
    i = nb.find(sig)
    if i < 0: return None
    o = i + len(sig) - 1
    e = match(nb, o, '{', '}')
    return None if e < 0 else nb[o + 1:e]

ic = norm(strip(open(sys.argv[2], encoding='utf-8').read()))
rr = norm(strip(open(sys.argv[3], encoding='utf-8').read()))
adopt = body_at(ic, 'privatevoidadoptIncoming(Callcall){')
offer = body_at(ic, 'privatevoidofferRelay(Callcall){')
removed = body_at(ic, 'publicvoidonCallRemoved(Callcall){')
ring = body_at(rr, 'privatevoidring(Call.Detailsd,intfrontUser,booleanotherCallUp){')
end = body_at(rr, 'voidend(){')
roffer = body_at(rr, 'staticRelayRingoffer(Contextapp,Callcall,intfrontUser,booleanotherCallUp,IdListeneronId){')
rcancel = body_at(rr, 'privatestaticvoidcancel(finalStringid){')
ends = body_at(rr, 'staticbooleanendsRing(intstate){')

# offer
fl = []
if adopt is None: fl.append('adoptIncoming not found')
elif 'recorders.put(call,r);call.registerCallback(r);offerRelay(call);' not in adopt:
    fl.append('adoptIncoming does not call offerRelay(call) right after the Recorder registers')
if ic.count('offerRelay(call);') != 1: fl.append('offerRelay(call) is called %d time(s), want 1' % ic.count('offerRelay(call);'))
if offer is None: fl.append('offerRelay not found')
else:
    for t in ('if(relays.containsKey(call))return;',
              'for(Callc:getCalls()){if(c==call)continue;intst=c.getState();if(st!=Call.STATE_DISCONNECTED&&st!=Call.STATE_DISCONNECTING){otherCallUp=true;break;}}',
              # NWP-20261223-04 changed this text: the offer now carries the call-id listener (PIN carrier-registry)
              'finalRelayRing[]mine=newRelayRing[1];mine[0]=RelayRing.offer(getApplicationContext(),call,'
              'ActivityManager.getCurrentUser(),otherCallUp,id->main.post(()->holdForRelay(call,mine[0],id)));'
              'relays.put(call,mine[0]);call.registerCallback(relayEnds);'):
        if t not in offer: fl.append('offerRelay lacks %s' % t)
pin('offer', fl)

# end
fl = []
t = ('privatefinalCall.CallbackrelayEnds=newCall.Callback(){@OverridepublicvoidonStateChanged(Callcall,intstate){'
     'if(!RelayRing.endsRing(state))return;RelayRingring=relays.get(call);if(ring!=null)ring.end();}};')
if t not in ic: fl.append('relayEnds does not end the ring for RelayRing.endsRing(state) only')
if removed is None or 'RelayRingring=relays.remove(call);if(ring!=null)ring.end();' not in removed:
    fl.append('onCallRemoved does not remove and end the ring of the call (the backstop)')
if ends != 'returnstate==Call.STATE_ACTIVE||state==Call.STATE_DISCONNECTING||state==Call.STATE_DISCONNECTED;':
    fl.append('endsRing is not exactly ACTIVE, DISCONNECTING or DISCONNECTED: %s' % ends)
pin('end', fl)

# once
fl = []
if end is None or 'synchronized(this){if(ended)return;ended=true;id=callId;}if(id!=null)cancel(id);' not in end:
    fl.append('end() does not return when ended and set ended under the lock')
if ring is None or 'synchronized(this){callId=got.callId;cancelNow=ended;}if(cancelNow)cancel(got.callId);' not in ring:
    fl.append('ring() does not cancel when end() came before its reply')
pin('once', fl)

# thread
fl = []
if rr.count('.ring(') != 1 or roffer is None or 'Threadt=newThread(()->r.ring(d,frontUser,otherCallUp),"nowhere-relay-ring");' not in roffer or 't.start();' not in roffer:
    fl.append('ring() is not started only on its own new Thread by offer()')
if 'privatevoidring(' not in rr: fl.append('ring() is not private')
if rr.count('DaemonSocket.roundTrip(') != 2: fl.append('%d daemon round trips, want 2' % rr.count('DaemonSocket.roundTrip('))
if ring is None or ring.count('DaemonSocket.roundTrip(') != 1: fl.append('the ring round trip is not in ring()')
if rcancel is None or not any('DaemonSocket.roundTrip(' in rcancel[o:e] for o, e in threads(rcancel)):
    fl.append('the cancel round trip is not inside a new Thread body in cancel()')
pin('thread', fl)

# rules
fl = []
if ring is None: fl.append('ring() not found')
else:
    for t in ('Stringiccid=NowhereInCallService.resolveSubIccid(app,d,subOut);',
              'booleanemergency=NowhereCallControlService.emergencyExemption(app,d)!=null;',
              'frame=RelayCalls.ringFrame(iccid,NowhereInCallService.numberOf(d),frontUser,otherCallUp,emergency);',
              'reply=DaemonSocket.roundTrip(frame,DaemonReadCap.forRequest(frame));',
              'RelayCalls.Ringgot=RelayCalls.ringReply(reply);'):
        if t not in ring: fl.append('ring() lacks %s' % t)
if rcancel is None: fl.append('cancel() not found')
else:
    for t in ('Stringframe=RelayCalls.cancelFrame(id);', 'reply=DaemonSocket.roundTrip(frame,DaemonReadCap.forRequest(frame));',
              'RelayCalls.cancelReply(reply)'):
        if t not in rcancel: fl.append('cancel() lacks %s' % t)
pin('rules', fl)

# log
fl = []
TAG = '"NowhereChooser",'
OKLOG = re.compile(r'"[^"]*"(\+RelayCalls\.logWords\((got|RelayCalls\.cancelReply\(reply\))\))?')
logs = re.findall(r'Log\.\w\((.*?)\);', rr)
for a in logs:
    if not a.startswith(TAG): fl.append('a log line with another tag: %s' % a)
    elif not OKLOG.fullmatch(a[len(TAG):]): fl.append('RelayRing logs %s' % a)
if len(logs) != 3: fl.append('%d log lines in RelayRing, want 3' % len(logs))
pin('log', fl)

# ---- NWP-20261220-18: the relay app's hand-off through the session chooser (call relay R4b) ----
hr = norm(strip(open(sys.argv[4], encoding='utf-8').read()))
ca = strip(open(sys.argv[5], encoding='utf-8').read())
onrecv = body_at(hr, 'publicvoidonReceive(Contextctx,Intentintent){')
refusal = body_at(hr, 'staticStringrefusal(Stringaction){')
# NWP-20261227-15 changed this check: before it answer had no call argument (NWP-20261227-11 added blob and prior).
answer = body_at(hr, 'privatestaticStringanswer(Contextapp,Stringaction,Stringring,Stringendpoint,Stringblob,Stringprior,Stringcall){')
hstate = body_at(hr, 'privatestaticStringstate(){')
hopen = body_at(hr, 'privatestaticStringopen(Stringring){')
hpush = body_at(hr, 'privatestaticStringpush(Stringblob,Stringprior){')  # NWP-20261227-11
hstore = body_at(hr, 'privatestaticStringstore(Contextapp,Stringendpoint){')
hrepl = body_at(hr, 'privatestaticvoidrepairLater(finalStringendpoint,finalbooleanrotated){')
hrep = body_at(hr, 'privatestaticvoidrepair(Stringendpoint){')
# NWP-20261224-11: phone A's re-pair at sign-in, package-visible for CredentialService.
hsign = body_at(hr, 'staticvoidrepairAtSignIn(Contextctx){')
# NWP-20261227-15: phone B's answer, outcome and hang-up for the relay app (call relay R5b).
haccept = body_at(hr, 'privatestaticStringaccept(Stringcall){')
houtcome = body_at(hr, 'privatestaticStringoutcome(Stringcall){')
hhangup = body_at(hr, 'privatestaticStringhangup(Stringcall){')

def calls(text, name):
    """Calls of name( in normalised text ("return" may run into it), its declaration (a type word before it) not counted."""
    return len(re.findall(r'(?:(?<![\w.])|(?<=return))' + name + r'\(', text or ''))

# handoff-manifest
fl = []
import xml.etree.ElementTree as ET
A = '{http://schemas.android.com/apk/res/android}'
PERM = 'com.nowhere.chooser.permission.RELAY'
try:
    mf = ET.parse(sys.argv[6]).getroot()
except ET.ParseError as e:
    mf = None; fl.append('the manifest does not parse: %s' % e)
if mf is not None:
    perms = [p for p in mf.iter('permission') if p.get(A + 'name') == PERM]
    if len(perms) != 1: fl.append('%d RELAY permission declarations, want 1' % len(perms))
    elif perms[0].get(A + 'protectionLevel') != 'signature': fl.append('the RELAY permission is %s, want signature' % perms[0].get(A + 'protectionLevel'))
    comps = [c for c in mf.iter() if (c.get(A + 'name') or '').endswith('RelayHandoffReceiver')]
    if len(comps) != 1: fl.append('%d components name RelayHandoffReceiver, want 1' % len(comps))
    else:
        c = comps[0]
        if c.tag != 'receiver' or c.get(A + 'name') not in ('.RelayHandoffReceiver', 'com.nowhere.chooser.RelayHandoffReceiver'):
            fl.append('RelayHandoffReceiver is a <%s> named %s' % (c.tag, c.get(A + 'name')))
        if c.get(A + 'exported') != 'true': fl.append('the receiver is not exported="true"')
        if c.get(A + 'permission') != PERM: fl.append('the receiver is guarded by %s, want %s' % (c.get(A + 'permission'), PERM))
        if len(list(c)): fl.append('the receiver has child elements (an intent filter): %s' % [x.tag for x in c])
pin('handoff-manifest', fl)

# handoff-gate
fl = []
GUARD = ('if(android.os.Process.myUserHandle().equals(android.os.UserHandle.getUserHandleForUid(android.os.Process.SYSTEM_UID)))'
         '{setResultData(refused);Log.i(TAG,"relayhand-off:refusedinuser0(NWP-20261220-18)");return;}')
GUARD = GUARD.replace('"relayhand-off:refusedinuser0(NWP-20261220-18)"', '"relay hand-off: refused in user 0 (NWP-20261220-18)"')
UNKNOWN = 'finalStringrefused=refusal(action);if(refused==null){setResultData("");return;}'
if onrecv is None: fl.append('onReceive not found')
else:
    u = onrecv.find(UNKNOWN); g = onrecv.find(GUARD); a = onrecv.find('finalPendingResultpr=goAsync();')
    if u < 0: fl.append('an unknown action does not answer "" and return first')
    if g < 0: fl.append('onReceive has no user-0 arm that answers its refusal and returns')
    if a < 0: fl.append('onReceive does not goAsync()')
    if not 0 <= u < g < a: fl.append('the unknown-action and user-0 returns are not both before goAsync (%d, %d, %d)' % (u, g, a))
    head = onrecv[:a] if a >= 0 else onrecv
    # NWP-20261227-15 changed this check: before it the forbidden calls had no accept, outcome or hangup.
    for t in ('DaemonSocket.', 'getSharedPreferences(', 'answer(', 'state(', 'open(', 'store(', 'push(', 'accept(', 'outcome(', 'hangup('):
        if t in head: fl.append('%s is reachable before goAsync, in the user-0 arm\'s reach' % t)
# NWP-20261227-15 changed this check: before it refusal covered four actions.
if refusal != ('if(ACTION_STATE.equals(action))return"unknown";if(ACTION_OPEN.equals(action))return"";'
               'if(ACTION_ENDPOINT.equals(action))return"bad";if(ACTION_RELAY_PUSH.equals(action))return"bad";'
               'if(ACTION_ACCEPT.equals(action))return"none";if(ACTION_OUTCOME.equals(action))return"unknown";'
               'if(ACTION_HANGUP.equals(action))return"none";returnnull;'):
    fl.append('refusal is not unknown / "" / bad / bad / none / unknown / none, else null: %s' % refusal)
pin('handoff-gate', fl)

# handoff-thread
fl = []
# NWP-20261227-15 changed this check: before it WITHIN passed no call to answer.
WITHIN = ('finalPendingResultpr=goAsync();booleanstarted=RelayCalls.within(()->{try{returnanswer(app,action,ring,endpoint,blob,prior,call);}'
          'catch(Throwablet){Log.w(TAG,"relay hand-off: failed "+t.getClass().getName());returnrefused;}},refused,DEADLINE_MS,'
          'out->{pr.setResultData(out);pr.finish();});')
if onrecv is not None:
    if calls(hr, 'answer') != 1 or onrecv.count(WITHIN) != 1:
        fl.append('onReceive does not hand answer() once to RelayCalls.within(.., refused, DEADLINE_MS, <set the result and finish>) right after goAsync()')
    if onrecv.count('pr.finish();') != 1 or onrecv.count('pr.setResultData(') != 1 or hr.count('.finish()') != 1:
        fl.append('the broadcast is finished outside RelayCalls.within\'s one answer')
    if 'RelayCalls.within(' in onrecv and not onrecv.endswith('if(!started)Log.w(TAG,"relay hand-off: no thread (NWP-20261220-18)");'):
        fl.append('a thread that does not start is not logged after within answered the refusal')
    # NWP-20261221-05 changed this check: before it the receiver started no thread at all. The one thread now is the
    # endpoint re-pair's, in repairLater (PIN handoff-repair-thread); the worker and its deadline stay RelayCalls.within's.
    if hr.count('newThread(') != 1 or 'newThread(' not in (hrepl or ''):
        fl.append('RelayHandoffReceiver starts a thread other than repairLater\'s re-pair: the worker and its deadline are RelayCalls.within\'s')
m = re.search(r'staticfinalintDEADLINE_MS=(\d+);', hr)
if not m or not 0 < int(m.group(1)) <= 8000: fl.append('DEADLINE_MS is not between 1 and 8000: the whole hand-off must end inside the 10 s foreground broadcast')
if answer is None: fl.append('answer() not found')
else:
    # NWP-20261227-15 changed this check: before it answer called state, open, store and push only.
    for n in ('state', 'open', 'store', 'push', 'accept', 'outcome', 'hangup'):  # push: NWP-20261227-11
        if calls(hr, n) != 1 or calls(answer, n) != 1: fl.append('%s() is not called once, from answer() only' % n)
    # Every action is named in answer(), the endpoint's included; an unknown action sends and writes nothing.
    ARMS = ('if(ACTION_STATE.equals(action)){Log.i(TAG,"relay hand-off: state (NWP-20261220-18)");returnstate();}'
            'if(ACTION_OPEN.equals(action)){Log.i(TAG,"relay hand-off: open (NWP-20261220-18)");returnopen(ring);}'
            'if(ACTION_RELAY_PUSH.equals(action)){Log.i(TAG,"relay hand-off: push (NWP-20261227-11)");returnpush(blob,prior);}'
            'if(ACTION_ENDPOINT.equals(action)){Log.i(TAG,"relay hand-off: endpoint (NWP-20261220-18)");returnstore(app,endpoint);}'
            'if(ACTION_ACCEPT.equals(action)){Log.i(TAG,"relay hand-off: accept (NWP-20261227-15)");returnaccept(call);}'
            'if(ACTION_OUTCOME.equals(action)){Log.i(TAG,"relay hand-off: outcome (NWP-20261227-15)");returnoutcome(call);}'
            'if(ACTION_HANGUP.equals(action)){Log.i(TAG,"relay hand-off: hangup (NWP-20261227-15)");returnhangup(call);}'
            'return"";')
    if answer != ARMS:
        fl.append('answer() does not name each of the seven actions and answer "" for any other: %s' % answer)
# NWP-20261224-11 changed this check: before it the round trips were four (state, open, two in repair).
# NWP-20261227-11 changed it again: push() is the seventh. NWP-20261227-15: accept(), outcome() and hangup() make ten.
if hr.count('DaemonSocket.') != 10 or (hstate or '').count('DaemonSocket.') != 1 or (hopen or '').count('DaemonSocket.') != 1 \
        or (hrep or '').count('DaemonSocket.') != 2 or (hrepl or '').count('DaemonSocket.') != 1 \
        or (hsign or '').count('DaemonSocket.') != 1 or (hpush or '').count('DaemonSocket.') != 1 \
        or (haccept or '').count('DaemonSocket.') != 1 or (houtcome or '').count('DaemonSocket.') != 1 \
        or (hhangup or '').count('DaemonSocket.') != 1:
    fl.append('the daemon round trips are not exactly one in state(), one in open(), one in push(), two in repair(), one in repairLater(), one in repairAtSignIn() and one each in accept(), outcome() and hangup() (NWP-20261227-11, NWP-20261227-15)')
if hr.count('getSharedPreferences(') != 2 or (hstore or '').count('getSharedPreferences(') != 1:
    fl.append('the preference write is not in store() alone (and the read in storedEndpoint)')
pin('handoff-thread', fl)

# handoff-rules
fl = []
for t in ('staticfinalStringACTION_STATE="com.nowhere.chooser.action.RELAY_STATE";',
          'staticfinalStringACTION_OPEN="com.nowhere.chooser.action.RELAY_OPEN";',
          'staticfinalStringACTION_ENDPOINT="com.nowhere.chooser.action.RELAY_ENDPOINT";',
          'staticfinalStringEXTRA_RING="ring";', 'staticfinalStringEXTRA_ENDPOINT="endpoint";',
          'finalStringring=intent.getStringExtra(EXTRA_RING);', 'finalStringendpoint=intent.getStringExtra(EXTRA_ENDPOINT);',
          # NWP-20261227-11: RELAY_PUSH and its two extras
          'staticfinalStringACTION_RELAY_PUSH="com.nowhere.chooser.action.RELAY_PUSH";',
          'staticfinalStringEXTRA_PUSH="push";', 'staticfinalStringEXTRA_PRIOR="prior";',
          'finalStringblob=intent.getStringExtra(EXTRA_PUSH);', 'finalStringprior=intent.getStringExtra(EXTRA_PRIOR);'):
    if t not in hr: fl.append('RelayHandoffReceiver lacks %s' % t)
m = re.search(r'staticfinalintREAD_CAP_MS=(\d+);', hr)
if not m or int(m.group(1)) > 8000: fl.append('READ_CAP_MS is not at most 8000')
# NWP-20261227-11 changed this check: before it state() was RelayCalls.stateWord of RELAY-STATUS's first line.
HERE = ('returnRelayCalls.hereWord(RelayCalls.untilNotBusy(()->DaemonSocket.roundTrip("RELAY-HERE\\n",'
        'Math.min(READ_CAP_MS,DaemonReadCap.forRequest("RELAY-HERE\\n"))),BUSY_ATTEMPTS,RelayHandoffReceiver::pause,BUSY_GAP_MS));')
if hstate != HERE:
    fl.append('state() is not RelayCalls.hereWord of the one-line RELAY-HERE, asked again while BUSY: %s' % hstate)
if hopen != 'Stringframe=RelayCalls.openFrame(ring);if(frame==null)return"";returnDaemonSocket.roundTrip(frame,Math.min(READ_CAP_MS,DaemonReadCap.forRequest(frame)));':
    fl.append('open() does not send RelayCalls.openFrame(ring) only, and nothing for null: %s' % hopen)
if hr.count('"RELAY-OPEN') != 0: fl.append('a RELAY-OPEN literal in RelayHandoffReceiver: the frame is openFrame\'s')
if hstore is None or not hstore.startswith('if(!RelayCalls.endpointOk(endpoint))return"bad";') or 'if(!e.commit())return"bad";' not in hstore \
        or not hstore.endswith('return"ok";') \
        or 'if(endpoint.isEmpty())e.remove(KEY_ENDPOINT);elsee.putString(KEY_ENDPOINT,endpoint);' not in hstore:
    fl.append('store() does not refuse a bad endpoint first, clear on "", and answer ok only on commit(): %s' % hstore)
pin('handoff-rules', fl)

# handoff-push (NWP-20261227-11): RELAY-HERE and RELAY-PUSH are sent only on the receiver's worker (state() and push(),
# each called once, from answer() only, which runs only inside RelayCalls.within: PIN handoff-thread). RELAY-PUSH's frame
# is RelayCalls.pushFrame's, refused with "bad" before any socket, and its answer RelayCalls.pushReply's of the reply.
PUSH = ('finalStringframe=RelayCalls.pushFrame(blob,prior);if(frame==null)return"bad";'
        'returnRelayCalls.pushReply(RelayCalls.untilNotBusy(()->DaemonSocket.roundTrip(frame,'
        'Math.min(READ_CAP_MS,DaemonReadCap.forRequest(frame))),BUSY_ATTEMPTS,RelayHandoffReceiver::pause,BUSY_GAP_MS));')
fl = []
if hpush != PUSH: fl.append('push() is not RelayCalls.pushReply of RelayCalls.pushFrame(blob, prior), "bad" with no socket: %s' % hpush)
if hr.count('"RELAY-HERE\\n"') != 2 or (hstate or '').count('"RELAY-HERE\\n"') != 2:
    fl.append('RELAY-HERE is sent outside state()')
if '"RELAY-PUSH' in hr or hr.count('RelayCalls.pushFrame(') != 1 or hr.count('RelayCalls.pushReply(') != 1:
    fl.append('a RELAY-PUSH frame or read in RelayHandoffReceiver that is not push()\'s')
if (answer or '').count('if(ACTION_RELAY_PUSH.equals(action)){Log.i(TAG,"relay hand-off: push (NWP-20261227-11)");returnpush(blob,prior);}') != 1:
    fl.append('answer() does not hand RELAY_PUSH to push(blob, prior)')
if hr.count('"RELAY-STATUS\\n"') != 1: fl.append('RELAY-STATUS is sent outside repair(): RELAY_STATE answers from RELAY-HERE')
pin('handoff-push', fl)

# handoff-r5b (NWP-20261227-15): RELAY_ACCEPT, RELAY_OUTCOME and RELAY_HANGUP read the "call" extra; each helper sends
# only its RelayCalls frame, answers its refusal word for an id isId refuses, caps the read at READ_CAP_MS and reads
# the reply only through its RelayCalls word map. They are reached only through answer() (PIN handoff-thread), so they
# run on RelayCalls.within's worker, never the main thread.
# NWP-20261227-15 changed this check: before it the receiver read only ring and endpoint extras.
fl = []
for t in ('staticfinalStringACTION_ACCEPT="com.nowhere.chooser.action.RELAY_ACCEPT";',
          'staticfinalStringACTION_OUTCOME="com.nowhere.chooser.action.RELAY_OUTCOME";',
          'staticfinalStringACTION_HANGUP="com.nowhere.chooser.action.RELAY_HANGUP";',
          'staticfinalStringEXTRA_CALL="call";', 'finalStringcall=intent.getStringExtra(EXTRA_CALL);'):
    if t not in hr: fl.append('RelayHandoffReceiver lacks %s' % t)
CAP = 'DaemonSocket.roundTrip(frame,Math.min(READ_CAP_MS,DaemonReadCap.forRequest(frame)))'
for nm, b, fr, no, word in (('accept', haccept, 'acceptFrame', 'none', 'acceptWord'),
                            ('outcome', houtcome, 'outcomeFrame', 'unknown', 'outcomeWord'),
                            ('hangup', hhangup, 'hangupFrame', 'none', 'hangupWord')):
    want = 'Stringframe=RelayCalls.%s(call);if(frame==null)return"%s";returnRelayCalls.%s(%s);' % (fr, no, word, CAP)
    if b != want: fl.append('%s() is not %s: %s' % (nm, want, b))
    if hr.count('RelayCalls.%s(' % fr) != 1: fl.append('RelayCalls.%s is called %d time(s), want 1' % (fr, hr.count('RelayCalls.%s(' % fr)))
for lit in ('"RELAY-ACCEPT', '"RELAY-OUTCOME', '"RELAY-HANGUP'):
    if lit in hr: fl.append('a %s literal in RelayHandoffReceiver: the frame is RelayCalls\' ' % lit)
i = onrecv.find('finalStringcall=intent.getStringExtra(EXTRA_CALL);') if onrecv else -1
a = onrecv.find('finalPendingResultpr=goAsync();') if onrecv else -1
if not 0 <= i < a: fl.append('the call extra is not read before goAsync (%d, %d)' % (i, a))
pin('handoff-r5b', fl)

# handoff-rotate (NWP-20261221-05): the stored endpoint is read before the write, and rotated(old, endpoint) is asked
# only after e.commit() returned true; it reaches repairLater, started from store() only. NWP-20261224-11 changed the
# call: repairLater(endpoint, RelayCalls.rotated(old, endpoint)) for every non-empty endpoint.
STORE_TAIL = 'if(!e.commit())return"bad";if(!endpoint.isEmpty())repairLater(endpoint,RelayCalls.rotated(old,endpoint));return"ok";'
fl = []
if hstore is None: fl.append('store() not found')
else:
    r = hstore.find('finalStringold=storedEndpoint(app);'); w = hstore.find('SharedPreferences.Editore=')
    if not 0 <= r < w: fl.append('store() does not read the stored endpoint (old) before the write (%d, %d)' % (r, w))
    if not hstore.endswith(STORE_TAIL):
        fl.append('store() does not ask RelayCalls.rotated(old, endpoint) only after e.commit() returned true: %s' % hstore)
if hr.count('RelayCalls.rotated(') != 1 or calls(hr, 'repairLater') != 1 or calls(hstore, 'repairLater') != 1:
    fl.append('the re-pair is not started once, from store() only')
pin('handoff-rotate', fl)

# handoff-repair-thread (NWP-20261221-05): repair() runs only on repairLater's own new Thread or in repairAtSignIn,
# never inside within's work; it reads RELAY-STATUS through roundTripLines with LONG_MS and sends one
# RelayCalls.pairFrame frame per onSims entry, each reply read through toggled. NWP-20261224-11 changed it: repairLater
# takes the rotated flag and calls repair last on its thread, only when rotated; repairAtSignIn is repair's second
# caller (PIN signin); both round trips go through untilNotBusy (PIN repair-busy).
fl = []
if hrepl is None: fl.append('repairLater() not found')
else:
    if hrepl.count('Threadworker=newThread(()->{') != 1 or hrepl.count('if(rotated)repair(endpoint);},"nowhere-relay-repair");') != 1 \
            or 'worker.start();' not in hrepl:
        fl.append('repairLater() does not start repair(endpoint), only when rotated, last on its own new Thread')
    if calls(hrepl, 'repair') != 1 or not any(o < hrepl.find('repair(endpoint)') < e for o, e in threads(hrepl)):
        fl.append('repair(endpoint) is not inside repairLater\'s new Thread body')
if calls(hr, 'repair') != 2 or calls(hrepl, 'repair') != 1 or calls(hsign, 'repair') != 1:
    fl.append('repair() is called %d time(s), want 2: once on repairLater\'s thread, once in repairAtSignIn' % calls(hr, 'repair'))
if hrep is None: fl.append('repair() not found')
else:
    for t in ('List<String>got=DaemonSocket.roundTripLines("RELAY-STATUS\\n",DaemonReadCap.LONG_MS);',
              'List<String>sims=RelayCalls.onSims(RelayCalls.parse(status.get()));',
              'for(Stringiccid:sims){finalStringframe=RelayCalls.pairFrame(iccid,endpoint);'
              'if(RelayCalls.toggled(RelayCalls.untilNotBusy(()->DaemonSocket.roundTrip(frame,DaemonReadCap.forRequest(frame)),'
              'BUSY_ATTEMPTS,RelayHandoffReceiver::pause,BUSY_GAP_MS))==RelayCalls.Toggle.DONE)n++;}'):
        if t not in hrep: fl.append('repair() lacks %s' % t)
if hr.count('RelayCalls.pairFrame(') != 1 or hr.count('"RELAY-PAIR') != 0:
    fl.append('a RELAY-PAIR frame in RelayHandoffReceiver that is not repair()\'s one RelayCalls.pairFrame(')
pin('handoff-repair-thread', fl)

# ---- NWP-20261224-11: a phone B's endpoint kept in the vault, phone A's re-pair at sign-in ----
def const(name):
    m = re.search(r'static final (?:int|long) ' .replace(' ', '') + name + r'=(\d+);', hr)
    return int(m.group(1)) if m else None
BUSY_CALL = ',BUSY_ATTEMPTS,RelayHandoffReceiver::pause,BUSY_GAP_MS)'

# handoff-keep: store() starts repairLater only after the commit and only for a non-empty endpoint (STORE_TAIL); its
# one thread sends RelayCalls.endpointFrame through untilNotBusy before repair, and repair only when rotated.
fl = []
if hstore is None or not hstore.endswith(STORE_TAIL) or calls(hstore, 'repairLater') != 1:
    fl.append('store() does not start repairLater(endpoint, RelayCalls.rotated(old, endpoint)) once, only after the commit and only for a non-empty endpoint')
if calls(hr, 'repairLater') != 1: fl.append('repairLater() is called %d time(s), want 1 (from store() only)' % calls(hr, 'repairLater'))
if hr.count('newThread(') != 1: fl.append('RelayHandoffReceiver starts %d thread(s), want 1: the endpoint is kept on the re-pair\'s own thread' % hr.count('newThread('))
KEEP = ('finalStringframe=RelayCalls.endpointFrame(endpoint);if(frame!=null){Stringkept=RelayCalls.untilNotBusy('
        '()->DaemonSocket.roundTrip(frame,DaemonReadCap.forRequest(frame))' + BUSY_CALL + ';')
if hrepl is None: fl.append('repairLater() not found')
else:
    th = threads(hrepl)
    k = hrepl.find(KEEP); r = hrepl.find('if(rotated)repair(endpoint);')
    if len(th) != 1 or not th[0][0] < k < r < th[0][1]:
        fl.append('repairLater\'s one thread does not send RelayCalls.endpointFrame through untilNotBusy before it calls repair (%d, %d)' % (k, r))
if hr.count('RelayCalls.endpointFrame(') != 1 or '"RELAY-ENDPOINT\\n' in hr:
    fl.append('a RELAY-ENDPOINT frame in RelayHandoffReceiver that is not repairLater\'s one RelayCalls.endpointFrame(')
if const('BUSY_ATTEMPTS') != 3 or const('BUSY_GAP_MS') != 2000:
    fl.append('the hand-off asks %s time(s), %s ms apart, want 3 and 2000' % (const('BUSY_ATTEMPTS'), const('BUSY_GAP_MS')))
pin('handoff-keep', fl)

# signin: the user-0 return before any socket; RELAY-ENDPOINT-GET read only through endpointGetReply; repair only for
# a non-empty endpoint; the log lines are literals naming one fixed word.
USER0 = 'if(android.os.Process.myUserHandle().equals(android.os.UserHandle.getUserHandleForUid(android.os.Process.SYSTEM_UID)))return;'
GET = ('Stringep=RelayCalls.endpointGetReply(RelayCalls.untilNotBusy(()->DaemonSocket.roundTrip("RELAY-ENDPOINT-GET\\n",'
       'DaemonReadCap.forRequest("RELAY-ENDPOINT-GET\\n")),SIGNIN_ATTEMPTS,RelayHandoffReceiver::pause,SIGNIN_GAP_MS));')
SIGN_TAIL = ('if(ep==null){Log.i(TAG,"relay sign-in: vault endpoint unknown (NWP-20261224-11)");return;}'
             'if(ep.isEmpty()){Log.i(TAG,"relay sign-in: vault endpoint none (NWP-20261224-11)");return;}'
             'Log.i(TAG,"relay sign-in: vault endpoint kept (NWP-20261224-11)");repair(ep);')
fl = []
if hsign is None: fl.append('static void repairAtSignIn(Context ctx) not found')
else:
    if not hsign.startswith(USER0) or not hsign.find(USER0) < hsign.find('DaemonSocket.'):
        fl.append('repairAtSignIn does not return in user 0 before any DaemonSocket call')
    if hsign != USER0 + GET + SIGN_TAIL:
        fl.append('repairAtSignIn is not: the user-0 return, RELAY-ENDPOINT-GET through untilNotBusy and endpointGetReply, '
                  'then unknown / none / kept, repair(ep) only for an endpoint: %s' % hsign)
if hr.count('"RELAY-ENDPOINT-GET\\n"') != 2 or hr.count('RelayCalls.endpointGetReply(') != 1:
    fl.append('RELAY-ENDPOINT-GET is sent or read outside repairAtSignIn\'s one endpointGetReply')
if const('SIGNIN_ATTEMPTS') != 10 or const('SIGNIN_GAP_MS') != 3000:
    fl.append('the sign-in asks %s time(s), %s ms apart, want 10 and 3000' % (const('SIGNIN_ATTEMPTS'), const('SIGNIN_GAP_MS')))
pin('signin', fl)

# signin-call: CredentialService's smsrole thread calls repairAtSignIn(this) once, after DefaultRoleRoam, in its own try,
# before finishUnit(); no other chooser source calls it.
import os
cs = norm(strip(open(sys.argv[9], encoding='utf-8').read()))
SMSROLE = ('if(intent!=null&&intent.getBooleanExtra("smsrole",false)){newThread(()->{try{SmsRoleRoam.applyAtSignIn(this);'
           'DefaultRoleRoam.applyAtSignIn(this);try{RelayHandoffReceiver.repairAtSignIn(this);}catch(Throwablet){'
           'android.util.Log.w("NowhereChooser","relay sign-in: failed "+t.getClass().getName());}}finally{finishUnit();}'
           '},"nowhere-smsrole").start();returnSTART_NOT_STICKY;}')
fl = []
if cs.count(SMSROLE) != 1: fl.append('the smsrole thread does not call RelayHandoffReceiver.repairAtSignIn(this) after DefaultRoleRoam, in its own try, before finishUnit()')
if cs.count('RelayHandoffReceiver.repairAtSignIn(') != 1: fl.append('CredentialService calls repairAtSignIn %d time(s), want 1' % cs.count('RelayHandoffReceiver.repairAtSignIn('))
for f in sorted(os.listdir(sys.argv[8])):
    if not f.endswith('.java') or f in ('CredentialService.java', 'RelayHandoffReceiver.java'): continue
    if 'repairAtSignIn(' in norm(strip(open(os.path.join(sys.argv[8], f), encoding='utf-8').read())):
        fl.append('%s calls repairAtSignIn' % f)
if calls(hr, 'repairAtSignIn') != 0: fl.append('RelayHandoffReceiver calls repairAtSignIn itself')
pin('signin-call', fl)

# repair-busy: repair()'s RELAY-STATUS (the whole multi-line reply kept for parse) and each RELAY-PAIR go through
# untilNotBusy.
STATUS = ('finalAtomicReference<List<String>>status=newAtomicReference<>(Collections.<String>emptyList());'
          'RelayCalls.untilNotBusy(()->{List<String>got=DaemonSocket.roundTripLines("RELAY-STATUS\\n",DaemonReadCap.LONG_MS);'
          'status.set(got==null?Collections.<String>emptyList():got);returngot==null||got.isEmpty()?"":got.get(0);}'
          + BUSY_CALL + ';List<String>sims=RelayCalls.onSims(RelayCalls.parse(status.get()));')
PAIR = 'RelayCalls.toggled(RelayCalls.untilNotBusy(()->DaemonSocket.roundTrip(frame,DaemonReadCap.forRequest(frame))' + BUSY_CALL + ')'
fl = []
if hrep is None or hrep.count(STATUS) != 1: fl.append('repair() does not read RELAY-STATUS through untilNotBusy, keeping the whole reply for parse')
if hrep is None or hrep.count(PAIR) != 1: fl.append('repair() does not send each RELAY-PAIR through untilNotBusy')
if (hrep or '').count('"RELAY-STATUS\\n"') != 1: fl.append('repair() sends RELAY-STATUS other than through untilNotBusy')
pin('repair-busy', fl)

# handoff-log
fl = []
HLOG = re.compile(r'TAG,"[^"]*"(\+t\.getClass\(\)\.getName\(\))?')
# NWP-20261221-05: the re-pair's one line holds counts only, in repair()'s finally.
REPLOG = 'TAG,"relay hand-off: endpoint re-sent to "+n+" of "+m+" pairing(s) (NWP-20261221-05)"'
hlogs = re.findall(r'Log\.\w\((.*?)\);', hr)
for a in hlogs:
    if not HLOG.fullmatch(a) and a != REPLOG: fl.append('RelayHandoffReceiver logs %s' % a)
if hlogs.count(REPLOG) != 1 or not (hrep or '').endswith('finally{Log.i(%s);}' % REPLOG):
    fl.append('repair() does not log its one counts-only line in its finally')
if len(hlogs) < 5: fl.append('%d log lines in RelayHandoffReceiver, want at least 5' % len(hlogs))
if 'android.util.Log.' in hr: fl.append('a qualified android.util.Log call escapes the log pin')
pin('handoff-log', fl)

# ---- NWP-20261223-04: phone A's carrier leg (call relay R5a): RelayCarrierHost and its registry ----
import os
chs = norm(strip(open(sys.argv[7], encoding='utf-8').read()))
hbind = body_at(chs, 'publicIBinderonBind(Intentintent){')
hhandle = body_at(chs, 'privatestaticvoidhandle(Stringid,Messagem){')
hclaim = body_at(chs, 'privatestaticbooleanclaim(finalStringid,finalEntrye,finalMessengerfrom){')
hdied = body_at(chs, 'privatestaticvoidclientDied(Stringid,Entrye,Messengerfrom){')
hreg = body_at(chs, 'staticvoidregister(StringcallId,Callcall){')
hunreg = body_at(chs, 'staticvoidunregister(Callcall){')
hold = body_at(ic, 'privatevoidholdForRelay(Callcall,RelayRingring,Stringid){')
MAINONLY = 'if(Looper.myLooper()!=Looper.getMainLooper()'

# carrier-manifest
fl = []
if mf is not None:
    comps = [c for c in mf.iter() if (c.get(A + 'name') or '').endswith('RelayCarrierHost')]
    if len(comps) != 1: fl.append('%d components name RelayCarrierHost, want 1' % len(comps))
    else:
        c = comps[0]
        if c.tag != 'service' or c.get(A + 'name') not in ('.RelayCarrierHost', 'com.nowhere.chooser.RelayCarrierHost'):
            fl.append('RelayCarrierHost is a <%s> named %s' % (c.tag, c.get(A + 'name')))
        if c.get(A + 'exported') != 'true': fl.append('the host is not exported="true"')
        if c.get(A + 'permission') != PERM: fl.append('the host is guarded by %s, want %s' % (c.get(A + 'permission'), PERM))
        if len(list(c)): fl.append('the host has child elements (an intent filter): %s' % [x.tag for x in c])
pin('carrier-manifest', fl)

# carrier-user0
fl = []
U0 = 'if(!android.os.Process.myUserHandle().equals(android.os.UserHandle.getUserHandleForUid(android.os.Process.SYSTEM_UID))){'
if hbind is None: fl.append('onBind not found')
else:
    if not hbind.startswith(U0): fl.append('onBind does not open with the refusal outside user 0')
    else:
        e = match(hbind, len(U0) - 1, '{', '}')
        if e < 0 or not hbind[:e + 1].endswith('returnnull;}'): fl.append('the refusal outside user 0 does not return null')
    if 'RelayCalls.isId(id)' not in (hbind or ''): fl.append('onBind does not check the call id with RelayCalls.isId')
pin('carrier-user0', fl)

# carrier-answer
fl = []
if hhandle is None: fl.append('handle not found')
else:
    if 'e.answeredForRelay=true;e.call.answer(VideoProfile.STATE_AUDIO_ONLY);' not in hhandle:
        fl.append('MSG_ANSWER does not mark answeredForRelay, then answer with VideoProfile.STATE_AUDIO_ONLY')
    if chs.count('.answer(') != 1: fl.append('%d answer( calls in RelayCarrierHost, want 1' % chs.count('.answer('))
    for t in ('elseif(what==RelayCarrierWire.MSG_HANGUP){e.call.disconnect();}',
              'elseif(what==RelayCarrierWire.MSG_DTMF){e.call.playDtmfTone((char)arg);}', 'else{e.call.stopDtmfTone();}'):
        if t not in hhandle: fl.append('handle lacks %s' % t)
    g = hhandle.find('if(what==RelayCarrierWire.MSG_DTMF&&!RelayCarrierWire.digitArgOk(arg))return;')
    u = hhandle.find('finalEntrye=REGISTRY.get(id);if(e==null){send(from,RelayCarrierWire.STATE_ENDED);return;}')
    c = hhandle.find('if(!claim(id,e,from))return;send(from,wire(e.call.getState()));')
    o = hhandle.find('e.call.answer(')
    if 'if(from==null)return;' not in hhandle: fl.append('a message without replyTo is not dropped')
    if not 0 <= g < u < c < o:
        fl.append('handle does not check the digit, answer an unknown id ENDED, then claim and send the state, before any Call operation (%d %d %d %d)' % (g, u, c, o))
    if 'elseif(!e.client.equals(from)){' not in hhandle: fl.append('a second client is not refused')
pin('carrier-answer', fl)

# carrier-death
fl = []
if hclaim is None or 'finalIBinder.DeathRecipientdr=()->MAIN.post(()->clientDied(id,e,from));' not in hclaim:
    fl.append('claim does not post the client\'s death onto the main looper, to clientDied')
elif hclaim.find('from.getBinder().linkToDeath(dr,0);}catch(RemoteExceptiondead){returnfalse;}') < 0 \
        or hclaim.find('from.getBinder().linkToDeath(dr,0);') > hclaim.find('e.client=from;'):
    fl.append('claim does not link to the client\'s death before it is the client, or goes on when the link fails')
if hdied is None: fl.append('clientDied not found')
else:
    if not hdied.startswith('if(REGISTRY.get(id)!=e||e.client==null||!e.client.equals(from))return;'):
        fl.append('clientDied acts for a call that left the registry or has another client')
    if 'if(RelayCarrierWire.hangUpOnClientDeath(e.answeredForRelay,wire(e.call.getState()))){e.call.disconnect();' not in hdied:
        fl.append('clientDied does not disconnect() under hangUpOnClientDeath(answeredForRelay, the wire state)')
pin('carrier-death', fl)

# carrier-registry
fl = []
if hreg is None or not hreg.startswith(MAINONLY + ')return;'): fl.append('register is not main-looper only')
elif 'if(!RelayCalls.isId(callId)||call==null||REGISTRY.containsKey(callId))return;' not in hreg:
    fl.append('register takes an id RelayCalls.isId refuses, or a second call for one id')
if hunreg is None or not hunreg.startswith(MAINONLY + '||call==null)return;'): fl.append('unregister is not main-looper only')
if chs.count('REGISTRY.put(') != 1 or 'REGISTRY.put(' not in (hreg or ''): fl.append('the registry is written outside register')
if 'REGISTRY.remove(' in chs or chs.count('it.remove();') != 1 or 'it.remove();' not in (hunreg or ''):
    fl.append('the registry loses an entry outside unregister')
src = sys.argv[8]
for f in sorted(os.listdir(src)):
    if not f.endswith('.java'): continue
    if f == 'NowhereInCallService.java': t = ic
    elif f == 'RelayCarrierHost.java': t = chs
    else: t = norm(strip(open(os.path.join(src, f), encoding='utf-8').read()))
    if f != 'NowhereInCallService.java':
        for n in ('RelayCarrierHost.register(', 'RelayCarrierHost.unregister('):
            if n in t: fl.append('%s calls %s' % (f, n))
if ic.count('RelayCarrierHost.register(') != 1 or hold != 'if(ring==null||relays.get(call)!=ring)return;RelayCarrierHost.register(id,call);':
    fl.append('NowhereInCallService registers outside holdForRelay, or holdForRelay registers a call that left relays: %s' % hold)
if calls(ic, 'holdForRelay') != 1 or 'id->main.post(()->holdForRelay(call,mine[0],id))' not in (offer or ''):
    fl.append('holdForRelay is not reached only from the ring\'s id listener, posted to the main looper')
if ic.count('RelayCarrierHost.unregister(') != 1 or 'if(ring!=null)ring.end();RelayCarrierHost.unregister(call);' not in (removed or ''):
    fl.append('onCallRemoved does not unregister the call beside ring.end()')
if rr.count('onId.onCallId(') != 1 or ring is None \
        or 'synchronized(this){callId=got.callId;cancelNow=ended;}if(cancelNow)cancel(got.callId);elseif(onId!=null)onId.onCallId(got.callId);' not in ring:
    fl.append('RelayRing calls the id listener off its not-ended path, decided under the lock that stores the id')
if 'synchronizedStringcallId(){returncallId;}' not in rr: fl.append('RelayRing has no synchronized callId()')
pin('carrier-registry', fl)

# carrier-log
fl = []
clogs = re.findall(r'Log\.\w\((.*?)\);', chs)
for a in clogs:
    v = re.sub(r'"(?:[^"\\]|\\.)*"', '', a)
    if not a.startswith('TAG,'): fl.append('a log line with another tag: %s' % a)
    if re.search(r'\b(number|call|callId|iccid|digit|id|arg|from|m)\b', v): fl.append('RelayCarrierHost logs %s' % a)
if len(clogs) < 5: fl.append('%d log lines in RelayCarrierHost, want at least 5' % len(clogs))
if 'android.util.Log.' in chs: fl.append('a qualified android.util.Log call escapes the log pin')
pin('carrier-log', fl)

# provision
fl = []
prov = method(ca, 'provisionRoamedApps')
if prov is None: fl.append('provisionRoamedApps not found')
else:
    if prov.count('"com.nowhere.relay"') != 1: fl.append('provisionRoamedApps names com.nowhere.relay %d time(s), want 1' % prov.count('"com.nowhere.relay"'))
    t = ('try{finalStringrelayApp="com.nowhere.relay";getPackageManager().getPackageInfo(relayApp,'
         'android.content.pm.PackageManager.MATCH_UNINSTALLED_PACKAGES);installExistingFor(relayApp,uid);}'
         'catch(android.content.pm.PackageManager.NameNotFoundExceptionabsent){}')
    if t not in prov: fl.append('provisionRoamedApps does not look com.nowhere.relay up and install-existing it, a no-op when absent')
    if prov.find(t) > prov.find('sendDaemonLines("GET-APPS\\n")'): fl.append('the relay app is not installed beside the push distributor, before GET-APPS')
pin('provision', fl)

bad = 0
for k in res:
    if res[k]:
        bad = 1
        print('--- FAIL: PIN %s: %s' % (k, '; '.join(res[k])))
    else: print('--- PASS: PIN %s' % k)
sys.exit(bad)
PYEOF

# suite <RelayCalls.java> <SettingsRows.java> <ProfileActivity.java> <NowhereInCallService.java> <RelayRing.java>
#       <RelayHandoffReceiver.java> <ChooserActivity.java> <AndroidManifest.xml> <RelayCarrierHost.java>
#       <RelayCarrierWire.java> <CredentialService.java> -> 0 pass, 1 a case or pin failed (only
# this may convict a mutant), 3 the cases did not compile or a check did not run. A cases compile failure does not stop
# the pins.
suite() {
  local rc_="$1" sr="$2" pa="$3" ic="$4" rr="$5" hr="$6" ca="$7" mf="$8" ch="$9" cw="${10}" cs="${11}" wt="${12}" d c p
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser" "$d/out"
  if [ -f "$rc_" ] && [ -f "$sr" ] && [ -f "$cw" ] && [ -f "$wt" ]; then
    cp "$rc_" "$d/src/com/nowhere/chooser/RelayCalls.java"
    cp "$sr" "$d/src/com/nowhere/chooser/SettingsRows.java"
    cp "$cw" "$d/src/com/nowhere/chooser/RelayCarrierWire.java"
    cp "$wt" "$d/src/com/nowhere/chooser/CallsWait.java"
    cp "$CASES" "$d/src/com/nowhere/chooser/RelayCallsCases.java"
    if "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -nowarn -d "$d/out" "$d"/src/com/nowhere/chooser/*.java 2>&1; then
      "$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.RelayCallsCases; c=$?
      [ "$c" -le 1 ] || c=3
    else
      echo "--- FAIL: COMPILE the cases did not compile"; c=3
    fi
  else
    echo "--- FAIL: CASE RelayCalls.java, SettingsRows.java, RelayCarrierWire.java or CallsWait.java does not exist: $rc_ $sr $cw $wt"; c=1
  fi
  if [ -f "$pa" ] && [ -f "$ic" ] && [ -f "$rr" ] && [ -f "$hr" ] && [ -f "$ca" ] && [ -f "$mf" ] && [ -f "$ch" ] && [ -f "$cs" ]; then
    python3 -I "$W/pins.py" "$pa" "$ic" "$rr" "$hr" "$ca" "$mf" "$ch" "$SRC" "$cs"; p=$?
  else echo "--- FAIL: PIN a pinned file does not exist: $pa $ic $rr $hr $ca $mf $ch $cs"; p=1; fi
  [ "$p" -le 1 ] || p=3
  rm -rf "$d"
  if [ "$c" -eq 3 ] || [ "$p" -eq 3 ]; then return 3; fi
  [ "$c" -eq 0 ] && [ "$p" -eq 0 ] && return 0
  return 1
}

echo "== $RC + $SR + $PA + $IC + $RR + $HR + $CA + $MF + $CH + $CW + $CS + $WT"
out=$(suite "$RC" "$SR" "$PA" "$IC" "$RR" "$HR" "$CA" "$MF" "$CH" "$CW" "$CS" "$WT" 2>&1); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then echo "FAILED (rc=$rc)"; exit 1; fi
[ "$MUTATE" = yes ] || { echo "PASS"; exit 0; }

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named check; one that does not apply or compile is a failure)"
# mut <label> <rc|sr|pa|ic|rr|hr|ca|mf|ch|cw|cs|wt> <convicting check, or - for the control that must survive> <perl-expr>
mut() {
  local label="$1" which="$2" want="$3" expr="$4" d orig m o rc r="$RC" s="$SR" p="$PA" i="$IC" q="$RR" h="$HR" a="$CA" f="$MF"
  local x="$CH" w="$CW" v="$CS" t="$WT"
  d=$(mktemp -d -p "$W") || return 1
  case "$which" in
    rc) orig="$RC"; m="$d/RelayCalls.java"; r="$m" ;;
    sr) orig="$SR"; m="$d/SettingsRows.java"; s="$m" ;;
    pa) orig="$PA"; m="$d/ProfileActivity.java"; p="$m" ;;
    ic) orig="$IC"; m="$d/NowhereInCallService.java"; i="$m" ;;
    rr) orig="$RR"; m="$d/RelayRing.java"; q="$m" ;;
    hr) orig="$HR"; m="$d/RelayHandoffReceiver.java"; h="$m" ;;
    ca) orig="$CA"; m="$d/ChooserActivity.java"; a="$m" ;;
    mf) orig="$MF"; m="$d/AndroidManifest.xml"; f="$m" ;;
    ch) orig="$CH"; m="$d/RelayCarrierHost.java"; x="$m" ;;
    cw) orig="$CW"; m="$d/RelayCarrierWire.java"; w="$m" ;;
    cs) orig="$CS"; m="$d/CredentialService.java"; v="$m" ;;
    wt) orig="$WT"; m="$d/CallsWait.java"; t="$m" ;;
    *) echo "  ERROR     $label -- unknown kind $which"; rm -rf "$d"; return 1 ;;
  esac
  if ! perl -0pe "$expr" "$orig" > "$m"; then echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(suite "$r" "$s" "$p" "$i" "$q" "$h" "$a" "$f" "$x" "$w" "$v" "$t" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$want" = - ]; then
    [ "$rc" -eq 0 ] && { echo "  survived  $label (control)"; return 0; }
    echo "  FAILED    $label -- the control did not survive (rc=$rc):"; printf '%s\n' "$o" | grep -- '--- FAIL'; return 1
  fi
  case "$rc" in
    1) if [[ "$o" == *"--- FAIL: $want"* ]]; then echo "  convicted $label (by $want)"; return 0; fi
       echo "  BROKEN    $label -- failed, but not by $want:"; printf '%s\n' "$o" | grep -- '--- FAIL'; return 1 ;;
    0) echo "  SURVIVED  $label"; return 1 ;;
    *) echo "  BROKEN    $label -- the mutant did not compile or run (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "M1 rows from a non-OK reply" rc "CASE R2-not-ok-BUSY" \
  's/if \(reply == null \|\| reply\.isEmpty\(\) \|\| !"OK"\.equals\(reply\.get\(0\)\)\) return/if (reply == null || reply.isEmpty()) return/' || fails=$((fails+1))
mut "M2 a row with no on/off state read as on" rc "CASE R3-bad-lines-skipped" \
  's/(else if \("off"\.equals\(f\[1\]\)\) on = false;\n\s*)else continue;/${1}else on = true;/' || fails=$((fails+1))
mut "M3 REVERT ignored by toggled" rc "CASE R6-revert-ERR-NOTOWNER" \
  's/return "OK"\.equals\(reply\) \|\| "OK UNCHANGED"\.equals\(reply\) \? Toggle\.DONE : Toggle\.REVERT;/return Toggle.DONE;/' || fails=$((fails+1))
mut "M4 REVERT ignored by the switch" pa "PIN revert" \
  's/if \(t == RelayCalls\.Toggle\.REVERT\) \{/if (false) {/' || fails=$((fails+1))
mut "M5 calls() true offline" sr "CASE R7-calls-stored-offline" \
  's/return "STORED"\.equals\(sessionType\) && !offline && hasName;/return "STORED".equals(sessionType) \&\& hasName;/' || fails=$((fails+1))
# M6, M7: NWP-20261205-19 re-aimed both at the NWP-20261204-31 shape (the row under SettingsRows.calls alone).
mut "M6 the Calls row outside SettingsRows.calls" pa "PIN calls-row" \
  's/if \(SettingsRows\.calls\(st, offline, hasName\)\) \{(\n\s*labels\.add\("Calls"\);)/{ boolean callsAsked = SettingsRows.calls(st, offline, hasName);$1/' || fails=$((fails+1))
mut "M7 the Calls line counted before RELAY-STATUS answers" pa "PIN calls-row" \
  's/values\.add\(RelayCalls\.shows\(relayRows\) \? /values.add(true ? /' || fails=$((fails+1))
mut "M7c no probe when the answer is not cached" pa "PIN calls-row" \
  's/if \(!RelayCalls\.shows\(relayRows\)\) probeRelayCalls\(relayGenNow\);//' || fails=$((fails+1))
# M7b: NWP-20270101-13 re-aimed it at CallsWait (it was the four-ask loop against PIN screen).
mut "M7b the Calls screen asks RELAY-STATUS four times, BUSY or not" pa "PIN calls-wait" \
  's/(\}, shown, waiting, CallsWait::pause, CallsWait\.GAP_MS, )CallsWait\.MAX_BUSY(, CallsWait\.MAX_EMPTY\);\n\s*if \(first == null\))/${1}4$2/' || fails=$((fails+1))
# NWP-20261227-05: a BUSY RELAY-STATUS read as an answer again.
mut "R1 probeRelayCalls back to one roundTripLines" pa "PIN busy-reads" \
  's/(private void probeRelayCalls\(.*?)RelayCalls\.untilNotBusy\(\(\) -> \{.*?\}, 2000\);/${1}last.set(DaemonSocket.roundTripLines("RELAY-STATUS\\n", DaemonReadCap.LONG_MS));/s' || fails=$((fails+1))
mut "R2 rereadRelayHere back to one roundTripLines" pa "PIN busy-reads" \
  's/(private void rereadRelayHere\(.*?)RelayCalls\.untilNotBusy\(\(\) -> \{.*?\}, 2000\);/${1}last.set(DaemonSocket.roundTripLines("RELAY-STATUS\\n", DaemonReadCap.LONG_MS));/s' || fails=$((fails+1))
mut "R3 sessionSimRow asks once" pa "PIN busy-reads" \
  's/(private void sessionSimRow\(.*?\}, )4(, ms -> \{)/${1}1$2/s' || fails=$((fails+1))
mut "M8 RELAY-PAIR sent on the UI thread" pa "PIN background" \
  's/new Thread\(\(\) -> \{(\n\s*\/\/ NWP-20270101-13: a BUSY .*?)\}, "relay-toggle"\)\.start\(\);/((Runnable) () -> {$1}).run();/s' || fails=$((fails+1))
# M9 (NWP-20261220-18 changed it: it was "a non-empty endpoint" against the empty-endpoint pin)
mut "M9 the RELAY-PAIR endpoint hard-coded empty again" pa "PIN endpoint" \
  's/RelayCalls\.pairFrame\(r\.iccid, RelayHandoffReceiver\.storedEndpoint\(getApplicationContext\(\)\)\)/"RELAY-PAIR\\n" + r.iccid + "\\n\\n"/' || fails=$((fails+1))
mut "M10 the label falls back to the ICCID" pa "PIN screen" \
  's/lab\.setText\(r\.label != null \? r\.label : "SIM"\);/lab.setText(r.label != null ? r.label : r.iccid);/' || fails=$((fails+1))
# NWP-20261128-67: the hand-off (call relay R4a).
mut "M11 the emergency bit always 0" rc "CASE R9-frame-emergency" \
  's/\(emergency \? "1" : "0"\)/"0"/' || fails=$((fails+1))
mut "M12 a number with a newline sent as it is" rc "CASE R10-number-empty-3" \
  's/else return "";(\n\s*\}\n\s*return b\.length)/else b.append(c);$1/' || fails=$((fails+1))
mut "M13 an uppercase id read as a call id" rc "CASE R12-unknown-0" \
  's/\(c >= \x27a\x27 && c <= \x27f\x27\)/(c >= \x27a\x27 && c <= \x27f\x27) || (c >= \x27A\x27 && c <= \x27F\x27)/' || fails=$((fails+1))
mut "M14 more sent than targets accepted" rc "CASE R12-unknown-2" \
  's/a < 0 \|\| b < 0 \|\| a > b \? null/a < 0 || b < 0 ? null/' || fails=$((fails+1))
mut "M15 an adopted call not offered" ic "PIN offer" \
  's/(call\.registerCallback\(r\);\n)\s*offerRelay\(call\);\n/$1/' || fails=$((fails+1))
mut "M16 the call itself counted as another call" ic "PIN offer" \
  's/if \(c == call\) continue;\n\s*//' || fails=$((fails+1))
mut "M17 every state change cancels the ring" ic "PIN end" \
  's/if \(!RelayRing\.endsRing\(state\)\) return;\n\s*//' || fails=$((fails+1))
mut "M18 an answer on phone A does not cancel" rr "PIN end" \
  's/return state == Call\.STATE_ACTIVE \|\| /return /' || fails=$((fails+1))
mut "M19 no backstop in onCallRemoved" ic "PIN end" \
  's/(RelayRing ring = relays\.remove\(call\);)\n\s*if \(ring != null\) ring\.end\(\);/$1/' || fails=$((fails+1))
mut "M20 an emergency callback relayed" rr "PIN rules" \
  's/boolean emergency = NowhereCallControlService\.emergencyExemption\(app, d\) != null;/boolean emergency = false;/' || fails=$((fails+1))
mut "M21 the reply logged" rr "PIN log" \
  's/"relay ring: " \+ RelayCalls\.logWords\(got\)/"relay ring: " + reply/' || fails=$((fails+1))
mut "M22 end() cancels twice" rr "PIN once" \
  's/if \(ended\) return;\n\s*//' || fails=$((fails+1))
mut "M23 a cancel due before the reply dropped" rr "PIN once" \
  's/\n\s*if \(cancelNow\) cancel\(got\.callId\);//' || fails=$((fails+1))
mut "M24 the ring sent on Telecom's thread" rr "PIN thread" \
  's/Thread t = new Thread\(\(\) -> r\.ring\(d, frontUser, otherCallUp\), "nowhere-relay-ring"\);\n\s*t\.setDaemon\(true\);\n\s*t\.start\(\);/r.ring(d, frontUser, otherCallUp);/' || fails=$((fails+1))
# NWP-20261220-18: the relay app's hand-off through the session chooser (call relay R4b).
mut "M25 the sealed ring size check 571" rc "CASE R15-572" \
  's/RING_SEALED_SIZE = 32 \+ 12 \+ 512 \+ 16;/RING_SEALED_SIZE = 32 + 12 + 512 + 15;/' || fails=$((fails+1))
# M26: NWP-20261227-11 re-aimed it from stateWord (gone) to hereWord: an answer the chooser did not get read as "off".
mut "M26 hereWord reads an unknown answer as off" rc "CASE H1-unknown-0" \
  's/("ERR-OFF"\.equals\(first\)\))\n(\s*)return "off";\n(\s*)return "unknown";/$1\n$2return "off";\n$3return "off";/' || fails=$((fails+1))
mut "M27 the RELAY permission at protectionLevel normal" mf "PIN handoff-manifest" \
  's/(android:name="com\.nowhere\.chooser\.permission\.RELAY"\n\s*android:protectionLevel=)"signature"/$1"normal"/' || fails=$((fails+1))
mut "M28 the round trip on the main thread" rc "CASE R18-caller-returns" \
  's/(\n\s*)worker\.start\(\);/$1worker.run();/' || fails=$((fails+1))
mut "M29 the user-0 guard removed" hr "PIN handoff-gate" \
  's/if \(android\.os\.Process\.myUserHandle\(\)\.equals\(\n\s*android\.os\.UserHandle\.getUserHandleForUid\(android\.os\.Process\.SYSTEM_UID\)\)\) \{\n.*?return;\n\s*\}\n//s' || fails=$((fails+1))
mut "M30 the endpoint logged" hr "PIN handoff-log" \
  's/Log\.i\(TAG, "relay hand-off: endpoint \(NWP-20261220-18\)"\);/Log.i(TAG, "relay hand-off: endpoint " + endpoint);/' || fails=$((fails+1))
mut "M31 pairFrame sends an invalid endpoint" rc "CASE R17-pair-invalid-0" \
  's/\(endpointOk\(endpoint\) \? endpoint : ""\)/endpoint/' || fails=$((fails+1))
mut "M32 RELAY_OPEN sent without openFrame" hr "PIN handoff-rules" \
  's/String frame = RelayCalls\.openFrame\(ring\);/String frame = ring == null ? null : "RELAY-OPEN\\n" + ring + "\\n";/' || fails=$((fails+1))
mut "M33 the receiver given an intent filter" mf "PIN handoff-manifest" \
  's/(android:permission="com\.nowhere\.chooser\.permission\.RELAY")\/>/$1>\n      <intent-filter><action android:name="com.nowhere.chooser.action.RELAY_OPEN"\/><\/intent-filter>\n    <\/receiver>/' || fails=$((fails+1))
mut "M34 the relay app not installed into a roamed user" ca "PIN provision" \
  's/\n\s*installExistingFor\(relayApp, uid\);//' || fails=$((fails+1))
mut "M35 a one-character endpoint accepted past 1024 bytes" rc "CASE R14-endpoint-refused-26" \
  's/return bytes <= ENDPOINT_MAX;/return bytes <= ENDPOINT_MAX + 1;/' || fails=$((fails+1))
mut "M36 no total deadline: a slow connect then a slow read hold the broadcast" rc "CASE R18-deadline" \
  's/worker\.join\(deadlineMs\);/worker.join();/' || fails=$((fails+1))
mut "M37 a late answer given a second time" rc "CASE R18-once-late" \
  's/if \(!done\.compareAndSet\(false, true\)\) return;\n\s*//' || fails=$((fails+1))
mut "M38 the hand-off deadline past the broadcast limit" hr "PIN handoff-thread" \
  's/static final int DEADLINE_MS = 8000;/static final int DEADLINE_MS = 12000;/' || fails=$((fails+1))
mut "M39 a code point narrowed to char before the surrogate check" rc "CASE R14-endpoint-ok-5" \
  's/if \(c >= 0xD800 && c <= 0xDFFF\) return false;/if (Character.isSurrogate((char) c)) return false;/' || fails=$((fails+1))
# NWP-20261221-05: the endpoint re-send (R4b).
mut "M40 a first endpoint (the sign-in case) read as a rotation" rc "CASE R19-first-endpoint" \
  's/stored != null && !stored\.isEmpty\(\) && /stored != null \&\& /' || fails=$((fails+1))
mut "M41 rotated ignores endpointOk" rc "CASE R19-invalid" \
  's/ && endpointOk\(incoming\)\n(\s*)&& !stored/\n$1\&\& !stored/' || fails=$((fails+1))
mut "M42 onSims returns off rows too" rc "CASE R20-on-only" \
  's/if \(r != null && r\.on\) sims\.add/if (r != null) sims.add/' || fails=$((fails+1))
mut "M43 the re-pair runs before the commit" hr "PIN handoff-rotate" \
  's/(if \(!e\.commit\(\)\) return "bad";)\n(\s*)(if \(!endpoint\.isEmpty\(\)\) repairLater\(endpoint, RelayCalls\.rotated\(old, endpoint\)\);)/$3\n$2$1/' || fails=$((fails+1))
mut "M44 the re-pair moved inside within's work" hr "PIN handoff-repair-thread" \
  's/if \(!endpoint\.isEmpty\(\)\) repairLater\(endpoint, RelayCalls\.rotated\(old, endpoint\)\);\n(\s*)return "ok";/if (RelayCalls.rotated(old, endpoint)) repair(endpoint);\n$1return "ok";/' || fails=$((fails+1))
mut "M45 the re-pair log line prints the endpoint" hr "PIN handoff-log" \
  's/"relay hand-off: endpoint re-sent to " \+ n/"relay hand-off: endpoint " + endpoint + " re-sent to " + n/' || fails=$((fails+1))
mut "M46 the stored endpoint read after the write" hr "PIN handoff-rotate" \
  's/(\n\s*final String old = storedEndpoint\(app\);)(\n\s*SharedPreferences\.Editor e = [^\n]*)/$2$1/' || fails=$((fails+1))
# NWP-20261224-11: a phone B's endpoint kept in the vault, phone A's re-pair at sign-in.
mut "M61 endpointFrame takes an empty endpoint" rc "CASE R24-no-frame-0" \
  's/if \(ep == null \|\| ep\.isEmpty\(\) \|\| !endpointOk\(ep\)\) return null;/if (ep == null || !endpointOk(ep)) return null;/' || fails=$((fails+1))
mut "M62 endpointGetReply takes non-canonical base64" rc "CASE R25-unknown-12" \
  's/\n\s*if \(!Base64\.getEncoder\(\)\.encodeToString\(raw\)\.equals\(b64\)\) return null;//' || fails=$((fails+1))
mut "M63 OK - read as an endpoint" rc "CASE R25-none" \
  's/if \("-"\.equals\(b64\)\) return "";/if ("-".equals(b64)) return b64;/' || fails=$((fails+1))
mut "M64 RELAY-ENDPOINT sent before the commit" hr "PIN handoff-keep" \
  's/(\n(\s*)if \(!e\.commit\(\)\) return "bad";)\n\s*if \(!endpoint\.isEmpty\(\)\) (repairLater\(endpoint, )RelayCalls\.rotated\(old, endpoint\)\);/\n$2if (!endpoint.isEmpty()) $3false);$1\n$2if (RelayCalls.rotated(old, endpoint)) repair(endpoint);/' || fails=$((fails+1))
mut "M65 repair run on a none answer" hr "PIN signin" \
  's/(Log\.i\(TAG, "relay sign-in: vault endpoint none \(NWP-20261224-11\)"\);)\n\s*return;/$1/' || fails=$((fails+1))
mut "M66 repairAtSignIn not called" cs "PIN signin-call" \
  's/\n\s*RelayHandoffReceiver\.repairAtSignIn\(this\);//' || fails=$((fails+1))
mut "M67 the user-0 return removed from repairAtSignIn" hr "PIN signin" \
  's/(static void repairAtSignIn\(Context ctx\) \{)\n\s*if \(android\.os\.Process\.myUserHandle\(\)\.equals\(\n\s*android\.os\.UserHandle\.getUserHandleForUid\(android\.os\.Process\.SYSTEM_UID\)\)\) return;/$1/' || fails=$((fails+1))
mut "M68 the endpoint in the sign-in log line" hr "PIN signin" \
  's/"relay sign-in: vault endpoint kept \(NWP-20261224-11\)"/"relay sign-in: vault endpoint kept " + ep/' || fails=$((fails+1))
mut "M69 untilNotBusy sleeps after the last call" rc "CASE R26-busy-spent" \
  's/if \(i > 0\) sleep\.accept\(gapMs\);\n(\s*)reply = call\.get\(\);\n(\s*)if \(!"BUSY"\.equals\(reply\)\) return reply;/reply = call.get();\n$1if (!"BUSY".equals(reply)) return reply;\n$2sleep.accept(gapMs);/' || fails=$((fails+1))
mut "M70 a second thread for RELAY-ENDPOINT" hr "PIN handoff-keep" \
  's/String kept = (RelayCalls\.untilNotBusy\(.*?BUSY_GAP_MS\));/final String[] k = new String[1];\n                        new Thread(() -> { k[0] = $1; }).start();\n                        String kept = k[0];/s' || fails=$((fails+1))
mut "M71 RELAY-STATUS sent bare" hr "PIN repair-busy" \
  's/RelayCalls\.untilNotBusy\(\(\) -> \{\n\s*List<String> got = (DaemonSocket\.roundTripLines\("RELAY-STATUS\\n", DaemonReadCap\.LONG_MS\));.*?BUSY_GAP_MS\);/status.set($1);/s' || fails=$((fails+1))
# NWP-20261227-11: RELAY_STATE from RELAY-HERE, and RELAY_PUSH.
mut "M72 hereWord reads the SIM's own phone as on" rc "CASE H1-off-OK_own" \
  's/if \("OK own"\.equals\(first\) \|\| /if ("OK own".equals(first)) return "on -";\n        if (/' || fails=$((fails+1))
mut "M73 pushReply's answer is the request's blob" hr "PIN handoff-push" \
  's/return (RelayCalls\.pushReply\(RelayCalls\.untilNotBusy\(.*?BUSY_GAP_MS\)\));/String kept = $1;\n        return "bad".equals(kept) || "own".equals(kept) ? kept : java.util.Base64.getEncoder().encodeToString(blob.getBytes());/s' || fails=$((fails+1))
mut "M74 pushReply takes a reply that is not one registration" rc "CASE H3-bad-14" \
  's/return blobOf\(b64\) != null \? b64 : "bad";\n(\s*\}\n\n\s*\/\*\* Calls call)/return b64.isEmpty() ? "bad" : b64;\n$1/' || fails=$((fails+1))
mut "M75 RELAY_STATE still reads RELAY-STATUS" hr "PIN handoff-rules" \
  's/DaemonSocket\.roundTrip\("RELAY-HERE\\n", Math\.min\(READ_CAP_MS, DaemonReadCap\.forRequest\("RELAY-HERE\\n"\)\)\)/DaemonSocket.roundTrip("RELAY-STATUS\\n", Math.min(READ_CAP_MS, DaemonReadCap.forRequest("RELAY-STATUS\\n")))/' || fails=$((fails+1))
mut "M76 RELAY-PUSH sent on the main thread, before goAsync" hr "PIN handoff-thread" \
  's/(\n(\s*)final PendingResult pr = goAsync\(\);)/\n$2if (ACTION_RELAY_PUSH.equals(action)) { setResultData(push(blob, prior)); return; }$1/' || fails=$((fails+1))
mut "M77 pushFrame takes any prior" rc "CASE H2-no-frame-15" \
  's/prior == null \|\| !\("-"\.equals\(prior\) \|\| pushTokenOk\(prior\)\)/prior == null/' || fails=$((fails+1))
# NWP-20261227-15: phone B's answer, outcome and hang-up (call relay R5b).
mut "M78 acceptFrame takes an uppercase id" rc "CASE F1-no-frame-1" \
  's/return isId\(call\) \? "RELAY-ACCEPT\\n"/return isId(call == null ? null : call.toLowerCase()) ? "RELAY-ACCEPT\\n"/' || fails=$((fails+1))
mut "M79 outcomeWord reads an unknown reply as a class" rc "CASE F2-outcome-unknown-8" \
  's/for \(String k : B_CLASSES\) \{/if (!c.isEmpty()) return c;\n        for (String k : B_CLASSES) {/' || fails=$((fails+1))
mut "M80 RELAY_ACCEPT refused as an unknown action" hr "PIN handoff-gate" \
  's/\n\s*if \(ACTION_ACCEPT\.equals\(action\)\) return "none";//' || fails=$((fails+1))
mut "M81 RELAY-ACCEPT sent on the main thread, before goAsync" hr "PIN handoff-gate" \
  's/(final PendingResult pr = goAsync\(\);)/if (ACTION_ACCEPT.equals(action)) { setResultData(accept(call)); return; }\n        $1/' || fails=$((fails+1))
mut "M82 the endpoint store reached by an unknown action" hr "PIN handoff-thread" \
  's/\n\s*return "";\n(\s*\}\n\n\s*\/\*\* NWP-20261227-11: RELAY-HERE \(one line\))/\n        return store(app, endpoint);\n$1/' || fails=$((fails+1))
mut "M83 hangupWord takes ERR-NOSESSION as hung up" rc "CASE F2-hangup-11" \
  's/"OK UNCHANGED"\.equals\(reply\) \? "ok" : "none"/"OK UNCHANGED".equals(reply) || "ERR-NOSESSION".equals(reply) ? "ok" : "none"/' || fails=$((fails+1))
# NWP-20261228-11: Profile > Calls' "Don't ring here" switch.
mut "M84 hereSetFrame's on and off swapped" rc "CASE H5-frame-dont-ring" \
  's/\(dontRing \? "off" : "on"\)/(dontRing ? "on" : "off")/' || fails=$((fails+1))
mut "M85 OK own shows the switch" rc "CASE H4-none-0" \
  's/(if \("OK off"\.equals\(first\)\) return Boolean\.TRUE;)/$1\n        if ("OK own".equals(first)) return Boolean.FALSE;/' || fails=$((fails+1))
mut "M86 OK on - read as do not ring" rc "CASE H4-on-none" \
  's/if \("OK off"\.equals\(first\)\) return Boolean\.TRUE;/if ("OK off".equals(first) || "OK on -".equals(first)) return Boolean.TRUE;/' || fails=$((fails+1))
mut "M87 the switch set after its listener" pa "PIN here-screen" \
  's/(private LinearLayout relayHereRow\(.*?)\n\s*sw\.setChecked\(dontRing\);[^\n]*(.*?\n\s*sw\.setOnCheckedChangeListener\(l\[0\]\);)/$1$2\n        sw.setChecked(dontRing);/s' || fails=$((fails+1))
mut "M88 RELAY-HERE read on the UI thread" pa "PIN here-background" \
  's/(\n\s*final Boolean here = RelayCalls\.hereSwitch\(RelayCalls\.untilNotBusy\(.*?\}, 2000\)\);)(\n\s*runOnUiThread\(\(\) -> \{)/$2$1/s' || fails=$((fails+1))
mut "M89 the nudge sent on OK UNCHANGED" pa "PIN here-nudge" \
  's/if \("OK"\.equals\(reply\)\) \{/if (t == RelayCalls.Toggle.DONE) {/' || fails=$((fails+1))
mut "M90 the nudge made implicit" pa "PIN here-nudge" \
  's/\n\s*\.setClassName\("com\.nowhere\.relay", "com\.nowhere\.relay\.push\.StartReceiver"\)\);/.setPackage("com.nowhere.relay"));/' || fails=$((fails+1))
# NWP-20270101-13: Profile > Calls waits out a held session lock (CallsWait).
mut "MW1 untilFree stops on the first BUSY" wt "CASE W1-busy-busy-ok" \
  's/if \(!"BUSY"\.equals\(reply\)\) return reply;/if (reply != null) return reply;/' || fails=$((fails+1))
mut "MW2 untilFree ignores maxBusy" wt "CASE W2-busy-spent" \
  's/\n\s*if \(asks >= maxBusy\) return reply;//' || fails=$((fails+1))
mut "MW3 an empty reply asked again with no cap" wt "CASE W3-empty-spent" \
  's/if \(empty >= maxEmpty \|\| asks >= maxBusy\) return "";/if (asks >= maxBusy) return "";/' || fails=$((fails+1))
mut "MW4 wanted not checked" wt "CASE W4-not-wanted" \
  's/if \(Thread\.currentThread\(\)\.isInterrupted\(\) \|\| !wanted\.getAsBoolean\(\)\) return null;/if (Thread.currentThread().isInterrupted()) return null;/' || fails=$((fails+1))
mut "MW5 onFirstBusy run at every BUSY" wt "CASE W1-busy-busy-ok" \
  's/if \(!busySeen\) \{/if (true) {/' || fails=$((fails+1))
mut "M91 openRelayCalls back to RelayCalls.untilNotBusy(.., 4, ..) for RELAY-HERE" pa "PIN calls-wait" \
  's/RelayCalls\.hereSwitch\(CallsWait\.untilFree\(\n\s*\(\) -> CallsWait\.held\(\) > 0 \? "BUSY"\n\s*: (DaemonSocket\.roundTrip\("RELAY-HERE\\n", DaemonReadCap\.LONG_MS\)),\n\s*shown, waiting, CallsWait::pause, CallsWait\.GAP_MS, CallsWait\.MAX_BUSY, CallsWait\.MAX_EMPTY\)\)/RelayCalls.hereSwitch(RelayCalls.untilNotBusy(() -> $1, 4, ms -> {\n                        try { Thread.sleep(ms); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }\n                    }, 2000))/' || fails=$((fails+1))
mut "M92 relayCallsRow sends with one sendDaemon" pa "PIN calls-wait" \
  's/reply = CallsWait\.untilFree\(\(\) -> (sendDaemon\(on\n.*?"\\n"\)), \(\) -> !SignOutGate\.begun\(\),\n.*?CallsWait\.MAX_EMPTY\);/reply = $1;/s' || fails=$((fails+1))
mut "M93 a held SIM change dropped when the screen is left (wanted = relayCallsLive)" pa "PIN calls-wait" \
  's/("\\n"\), )\(\) -> !SignOutGate\.begun\(\),/$1() -> relayCallsLive(gen),/' || fails=$((fails+1))
mut "M94 relayCallsRow's release() outside its finally" pa "PIN calls-wait" \
  's/\} finally \{\n(\s*)CallsWait\.release\(\);\n(\s*)\}/} finally {\n$2}\n$2CallsWait.release();/' || fails=$((fails+1))
mut "M95 openRelayCalls reads RELAY-STATUS while a change is held" pa "PIN calls-wait" \
  's/java\.util\.List<String> got = CallsWait\.held\(\) > 0 \? java\.util\.Collections\.singletonList\("BUSY"\)\n\s*: /java.util.List<String> got = /' || fails=$((fails+1))
mut "M96 relayHereRow sends with one sendDaemon" pa "PIN calls-wait" \
  's/reply = CallsWait\.untilFree\(\(\) -> (sendDaemon\(RelayCalls\.hereSetFrame\(off\)\)),\n.*?CallsWait\.MAX_EMPTY\);/reply = $1;/s' || fails=$((fails+1))
mut "M97 a held here change dropped when the screen is left (wanted = relayCallsLive)" pa "PIN calls-wait" \
  's/(sendDaemon\(RelayCalls\.hereSetFrame\(off\)\),\n\s*)\(\) -> !SignOutGate\.begun\(\),/$1() -> relayCallsLive(gen),/' || fails=$((fails+1))
mut "M98 WAIT_SET drawn visible" pa "PIN calls-wait" \
  's/waitSet\.setVisibility\(android\.view\.View\.GONE\);\n(\s*)box\.addView\(waitSet/waitSet.setVisibility(android.view.View.VISIBLE);\n$1box.addView(waitSet/' || fails=$((fails+1))
mut "M99 openRelayCalls draws after the screen was left" pa "PIN calls-wait" \
  's/if \(first == null\) return;/if (first == null) { }/' || fails=$((fails+1))
mut "C7 a comment-only edit in openRelayCalls (control)" pa - \
  's/(\n(\s*)final String first = CallsWait\.untilFree\()/\n$2\/\/ a comment that changes nothing; RelayCalls.untilNotBusy(() -> "x", 4, null, 2000); Thread.sleep(1); Log.i("x", reply);$1/' || fails=$((fails+1))
mut "C6 a comment-only edit in relayHereRow (control)" pa - \
  's/(l\[0\] = \(b, off\) -> \{\n)/$1            \/\/ a comment that changes nothing; sendBroadcast(new Intent("x")); Log.i("x", reply); "RELAY-HERE\\n";\n/' || fails=$((fails+1))
mut "C5 a comment-only edit in CredentialService (control)" cs - \
  's/(\n(\s*)RelayHandoffReceiver\.repairAtSignIn\(this\);)/\n$2\/\/ a comment that changes nothing; RelayHandoffReceiver.repairAtSignIn(this);$1/' || fails=$((fails+1))
# NWP-20261223-04: phone A's carrier leg (call relay R5a).
mut "M47 binderDied without the disconnect" ch "PIN carrier-death" \
  's/(hangUpOnClientDeath\(e\.answeredForRelay, wire\(e\.call\.getState\(\)\)\)\) \{\n)\s*e\.call\.disconnect\(\);\n/$1/' || fails=$((fails+1))
mut "M48 hangUpOnClientDeath ignores ENDED" cw "CASE R23-death-answered-2" \
  's/return answeredForRelay && wireState != STATE_ENDED;/return answeredForRelay;/' || fails=$((fails+1))
mut "M49 the host exported with no permission" mf "PIN carrier-manifest" \
  's/(<service android:name="\.RelayCarrierHost" android:exported="true")\n\s*android:permission="com\.nowhere\.chooser\.permission\.RELAY"\/>/$1\/>/' || fails=$((fails+1))
mut "M50 onBind answers in a session user" ch "PIN carrier-user0" \
  's/if \(!android\.os\.Process\.myUserHandle\(\)\.equals\(/if (android.os.Process.myUserHandle().equals(/' || fails=$((fails+1))
mut "M51 ANSWER with STATE_BIDIRECTIONAL" ch "PIN carrier-answer" \
  's/e\.call\.answer\(VideoProfile\.STATE_AUDIO_ONLY\);/e.call.answer(VideoProfile.STATE_BIDIRECTIONAL);/' || fails=$((fails+1))
mut "M52 wireState maps HOLDING to UP" cw "CASE R21-wire-HOLDING" \
  's/if \(telecomState == stateActive\) return STATE_UP;/if (telecomState == stateActive || telecomState == stateActive - 1) return STATE_UP;/' || fails=$((fails+1))
mut "M53 NowhereInCallService registers before the call id arrived (null id)" ic "PIN carrier-registry" \
  's/(relays\.put\(call, mine\[0\]\);)/$1\n            RelayCarrierHost.register(mine[0].callId(), call);/' || fails=$((fails+1))
mut "M54 RelayRing calls the listener after end() ran" rr "PIN carrier-registry" \
  's/if \(cancelNow\) cancel\(got\.callId\);\n\s*else if \(onId != null\) onId\.onCallId\(got\.callId\);/if (cancelNow) cancel(got.callId);\n        if (onId != null) onId.onCallId(got.callId);/' || fails=$((fails+1))
mut "M55 a Call operation before the client's death is linked" ch "PIN carrier-answer" \
  's/(final Entry e = REGISTRY\.get\(id\);\n)/$1        if (e != null \&\& what == RelayCarrierWire.MSG_ANSWER) e.call.answer(VideoProfile.STATE_AUDIO_ONLY);\n/' || fails=$((fails+1))
mut "M56 claim goes on when the death link fails" ch "PIN carrier-death" \
  's/catch \(RemoteException dead\) \{\n\s*return false;\n\s*\}/catch (RemoteException dead) {\n        }/' || fails=$((fails+1))
mut "M57 a second client drives the call" ch "PIN carrier-answer" \
  's/\} else if \(!e\.client\.equals\(from\)\) \{/} else if (false) {/' || fails=$((fails+1))
mut "M58 a digit outside 0-9 * # A-D played" cw "CASE R22-digit-bad-97" \
  's/\(d >= \x27A\x27 && d <= \x27D\x27\)/(d >= \x27A\x27 \&\& d <= \x27D\x27) || (d >= \x27a\x27 \&\& d <= \x27d\x27)/' || fails=$((fails+1))
mut "M59 the host logs the call" ch "PIN carrier-log" \
  's/"relay carrier: client claimed a call \(NWP-20261223-04\)"/"relay carrier: client claimed " + id/' || fails=$((fails+1))
mut "M60 a removed call registered by a late id" ic "PIN carrier-registry" \
  's/if \(ring == null \|\| relays\.get\(call\) != ring\) return;\n\s*//' || fails=$((fails+1))
mut "C4 a comment-only edit in RelayCarrierHost (control)" ch - \
  's/(    private static void handle\(String id, Message m\) \{\n)/$1        \/\/ a comment that changes nothing; e.call.answer(VideoProfile.STATE_BIDIRECTIONAL); Log.i(TAG, id);\n/' || fails=$((fails+1))
mut "C3 a comment-only edit in RelayHandoffReceiver (control)" hr - \
  's/(    private static String open\(String ring\) \{\n)/$1        \/\/ a comment that changes nothing; DaemonSocket.roundTrip("RELAY-OPEN\\n", 1); Log.i(TAG, ring);\n/' || fails=$((fails+1))
mut "C2 a comment-only edit in RelayRing (control)" rr - \
  's/(    void end\(\) \{\n)/$1        \/\/ a comment that changes nothing; DaemonSocket.roundTrip(frame, 1); Log.i("x", reply);\n/' || fails=$((fails+1))
mut "C1 a comment-only edit (control)" pa - \
  's/(private void showRelayCalls\([^\n]*\{\n)/$1        \/\/ a comment that changes nothing; "RELAY-PAIR\\n"; labels.add("Calls");\n/' || fails=$((fails+1))
if [ "$fails" -ne 0 ]; then echo "FAILED: $fails mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant convicted, the control survived"
