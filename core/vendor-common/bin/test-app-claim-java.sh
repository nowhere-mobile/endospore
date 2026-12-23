#!/usr/bin/env bash
# test-app-claim-java.sh [--mutate] -- NWP-20261015-27: AppClaim's claim-record reader, receipt scoping and hold/release
# diff, the strict receipt reader (NWP-20261111-16), the holder's name per hold (NWP-20261125-06) and the hold notice
# (NWP-20270102-18: AppHoldNotice.java, HeldElsewhereCopy.java, and pins on CredentialService.java's claims branch) and
# the holder's half of remote release (NWP-20270103-11: ReleaseHonour.java and CredentialService.java's honour step),
# compiled and EXECUTED (core/chooser/tests/app-claim/run.sh says how). NWP-20270103-10 adds the asking half of remote
# release: ReleaseAsk.java (pure), CredentialService.java's completeReleaseAsks in the claims cycle, and pins on
# ProfileActivity.java's Ask (ReleaseAskCases.java).
#
# The files it reads, by name, for ci/mutate-gate.sh: the cases AppClaimCases.java, HoldNoticeCases.java and
# ReleaseHonourCases.java; the sources ReleaseHonour.java and
# ReleaseAskCases.java, the sources ReleaseAsk.java and ProfileActivity.java beside the four above, SaveLinesRefresh.java, BackNowCycle.java and AppHeld.java
# (pinned); and the Android stubs the second compile runs CredentialService's claims cycle over
# (core/chooser/tests/app-claim/stubs/): Context.java, PackageManager.java, ApplicationInfo.java, Notification.java,
# NotificationChannel.java, NotificationManager.java, UsageStatsManager.java, UsageEvents.java, Log.java, AppHeld.java,
# DaemonSocket.java and R.java.
#
# WHY THIS IS COMMITTED. AppClaim enforces the 2026-09-08 per-app concurrency decision by suspending packages another
# handset holds, and its header names the one failure it is built around: a hold that did not happen must never read as
# one. The reader carries the rule that cost NWP-20260911-01 a day -- an UNREADABLE record returns null and changes
# nothing, an EMPTY one releases every hold -- and the Go writer is tested while this reader was not.
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
# --mutate re-runs it against deliberately broken copies, each of which must fail a CASE (a copy that no longer
# compiles convicts nothing and is reported).
#
#   bash test-app-claim-java.sh            # the cases
#   bash test-app-claim-java.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail
MUTATE=no; for a in "$@"; do [ "$a" = --mutate ] && MUTATE=yes; done
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CH="$ROOT/core/chooser"
RUN="$CH/tests/app-claim/run.sh"
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-app-claim-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
export JAVAC JAVA
# Every temp of this suite lives inside $M (run.sh makes and removes its own).
M=$(mktemp -d) || exit 2
trap 'rm -rf "$M"' EXIT

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

echo "== the cases =="
bash "$RUN" "$CH"; rc=$?
if [ "$rc" = 0 ]; then ok "every case passes"; else no "the suite did not pass (run.sh exit $rc: 1 a case, 2 cannot run, 3 no compile)"; fi

if [ "$MUTATE" = yes ] && [ "$rc" = 0 ]; then
  echo
  echo "== mutations (each MUST be convicted by a case) =="
  mutate(){ # mutate <label> <file under the chooser dir> <sed script>
    rm -rf "$M/c"; mkdir -p "$M/c/src/com/nowhere/chooser"
    local src
    for src in AppClaim.java AppHoldNotice.java HeldElsewhereCopy.java CredentialService.java ReleaseHonour.java \
               SaveLinesRefresh.java BackNowCycle.java AppHeld.java ReleaseAsk.java ProfileActivity.java; do
      cp "$CH/src/com/nowhere/chooser/$src" "$M/c/src/com/nowhere/chooser/"
    done
    local f="$M/c/$2"
    if ! sed -i "$3" "$f" 2>"$M/err"; then no "MUTATION BROKEN (sed): $1"; return; fi
    if cmp -s "$f" "$CH/$2"; then no "MUTATION INERT: $1"; return; fi
    bash "$RUN" "$M/c" >/dev/null 2>&1; local r=$?
    case "$r" in
      1) ok "convicted: $1" ;;
      0) no "NOT CONVICTED: $1 -- suite passes on broken code" ;;
      *) no "MUTATION BROKEN (run.sh exit $r, not a case): $1" ;;
    esac
  }
  A=src/com/nowhere/chooser/AppClaim.java
  mutate "an unreadable record (directory/EACCES) reads as empty, not null" $A '/static java.util.LinkedHashMap<String, String> readClaimsFile/,/^    }$/s/return null;/return new java.util.LinkedHashMap<>();/'
  mutate "claimedElsewhere of an unreadable record is no longer empty"       $A 's/return m == null ? java.util.Collections.<String>emptySet()/return m == null ? null/'
  mutate "the package '\/' check removed"                                    $A 's/if (!pkg.isEmpty() \&\& pkg.indexOf(.\/.) < 0) out.put/if (!pkg.isEmpty()) out.put/'
  mutate "the unit's trim removed"                                           $A 's/ln.substring(tab + 1, tab2)).trim();/ln.substring(tab + 1, tab2));/'
  mutate "M5 parseClaims keeps the third column in the unit"                   $A 's/String unit = (tab2 < 0 ? ln.substring(tab + 1) : ln.substring(tab + 1, tab2)).trim();/String unit = ln.substring(tab + 1).trim();/'
  mutate "M6 parseClaimNames ignores the third column"                         $A 's/if (!name.isEmpty() \&\& !control) out.put(pkg, name);//'
  mutate "M7 holdGroups always uses the fallback"                              $A 's/String where = n == null || n.isEmpty() ? fallback : n;/String where = fallback;/'
  mutate "the receipt's user check removed"                                  $A 's/matched = ln.equals(want); continue;/matched = true; continue;/'
  mutate "diff's release side inverted"                                      $A 's/for (String pkg : have) if (!want.containsKey(pkg)) toRelease.add(pkg);/for (String pkg : have) if (want.containsKey(pkg)) toRelease.add(pkg);/'
  mutate "applyFromFile diffs before it checks for an unreadable record"     $A '/Result applyFromFile(/,/^    }$/{s/if (want == null) {/if (false) {/}'
  mutate "M1 readReceiptFile returns empty for an existing unopenable receipt" $A '/static java.util.List<String> readReceiptFile(/,/^    }$/s/return null;/return new java.util.ArrayList<>();/'
  mutate "M2 parseReceipt(Reader) swallows a read error"                       $A '/static java.util.List<String> parseReceipt(java.io.Reader/,/^    }$/{s/^        while ((ln = r.readLine()) != null) {$/        try { while ((ln = r.readLine()) != null) {/;s/^        return out;$/        } catch (java.io.IOException e) {}\n        return out;/}'
  mutate "M3 applyFromFile diffs against an unreadable receipt"                $A '/Result applyFromFile(/,/^    }$/{s/if (have == null) {/if (false) {/}'
  mutate "M4 clearReceipt rewrites the receipt after an unreadable read"       $A '/static void clearReceipt(/,/^    }$/{s/if (held == null) {/if (false) {/}'
  # NWP-20270102-18: the hold notice.
  H=src/com/nowhere/chooser/AppHoldNotice.java
  S=src/com/nowhere/chooser/CredentialService.java
  mutate "HN1 toAnnounce drops the intersection with the apps used here"      $H 's/if (p == null || !usedHere.contains(p)) continue;/if (p == null) continue;/'
  mutate "HN2 toAnnounce drops the noticed filter"                            $H '/if (noticed != null \&\& noticed.contains(p)) continue;/d'
  mutate "HN3 prune never drops"                                              $H 's/for (String p : noticed) if (claimedElsewhere.contains(p)) out.add(p);/for (String p : noticed) out.add(p);/'
  mutate "HN4 the title loses the fallback holder"                            $H 's/String where = holder == null || holder.isEmpty() ? HeldElsewhereCopy.WHERE : holder;/String where = holder;/'
  mutate "HN5 the claims cycle announces after AppHeld.refresh"               $S '/static void claimsCycle(/,/^    }$/{/^ *announceHolds(ctx, userId, applied);$/d;s/^\( *\)AppHeld.refresh(ctx);$/&\n\1announceHolds(ctx, userId, applied);/}'
  mutate "HN6 the notice's log line names the posted packages"                $S 's/"hold notice: announced=" + nAnnounced/"hold notice: announced=" + posted/'
  mutate "HN7 applyFromFile reports releases as held"                         $A 's/for (Result h : holds) if (h.state == APPLIED) held.addAll(h.changed);/for (Result h : holds) if (h.state == APPLIED) held.addAll(h.changed); if (rel != null) held.addAll(rel.changed);/'
  mutate "HN8 the claims cycle is not serialized"                             $S 's/^        synchronized (CLAIMS_CYCLE_LOCK) {$/        {/'
  mutate "HN9 announceHolds posts before it writes the noticed file"          $S '/static void announceHolds(/,/^    }$/{/^ *if (!noticed.equals(before) || !pendingBefore.isEmpty()) {$/{N;N;h;d};/^ *int nAnnounced = posted.size();$/{x;G}}'
  mutate "HN10 the cancel list is changed minus held again"                   $S 's/java.util.List<String> released = applied.released;/java.util.List<String> released = new java.util.ArrayList<>(applied.changed); released.removeAll(applied.held);/'
  mutate "HN11 a refused hold drops the release from the result"              $A 's/return new Result(h.state, h.changed, h.refused, held, released);/return new Result(h.state, h.changed, h.refused, held, java.util.Collections.<String>emptyList());/'
  mutate "HN12 a failed post keeps the new noticed file"                      $S 's/^            if (wrote) {$/            if (false) {/'
  mutate "HN13 a release is cancelled only after the noticed file is written"  $S '/static void announceHolds(/,/^    }$/{/^ *for (String pkg : released) {$/,/^ *}$/d;s/^\( *\)writeNoticed(f, AppHoldNotice.render(noticed)); wrote = true;$/&\n\1for (String pkg : released) nm.cancel(pkg, AppHoldNotice.NOTIF_ID);/}'
  mutate "HN14 a failed post puts the unpruned previous file back"            $S 's/^                    if (keep.equals(before) \&\& pending.equals(pendingBefore)) {$/                    if (true) {/'
  mutate "HN15 a failed cancel is ignored (RF-006)"                             $S 's/catch (Throwable bad) { uncancelled.add(pkg); }/catch (Throwable bad) { }/g'
  mutate "HN16 a package pruned from the file is not cancelled (no retry)"     $S 's/for (String pkg : before) if (!noticed.contains(pkg)) stale.add(pkg);//'
  mutate "HN17 a failed cancel posts nothing but forgets the package"         $S 's/java.util.Set<String> pending = new java.util.LinkedHashSet<>(uncancelled);/java.util.Set<String> pending = new java.util.LinkedHashSet<>();/'
  mutate "HN18 a notice the rollback cannot cancel is taken back"             $S 's/if (!stillUp.contains(pkg)) keep.remove(pkg);/keep.remove(pkg);/'
  mutate "HN19 a failed cancel is written as noticed, not pending (RF-007)"   $S 's/^ *noticed.removeAll(pending);$/                noticed.addAll(pending);/'
  mutate "HN20 a pending package claimed again is not announced (RF-007)"     $S 's/if (claims.containsKey(pkg) \&\& onRecord.contains(pkg) \&\& !released.contains(pkg)) heldAgain.add(pkg);//'
  mutate "HN21 a pending package about to be posted is cancelled first"       $S 's/^ *stale.removeAll(built.keySet());$//'
  mutate "HN22 parse reads a pending line as noticed"                         $H 's/if ((ln.charAt(0) == PENDING) != pending) continue;/if (pending \&\& ln.charAt(0) != PENDING) continue;/;s/if (pending) ln = ln.substring(1);/if (ln.charAt(0) == PENDING) ln = ln.substring(1);/'
  mutate "HN23 a failed post forgets a pending package it never posted"       $S 's/if (pendingBefore.contains(pkg) \&\& !posted.contains(pkg)) pending.add(pkg);//'
  mutate "HN24 a pending package claimed again is announced without a receipt line (RF-008)" $S 's/if (claims.containsKey(pkg) \&\& onRecord.contains(pkg) \&\& /if (claims.containsKey(pkg) \&\& /'
  mutate "HN25 an unreadable receipt reads as a hold of every pending package (RF-008)" $S 's/? null : AppClaim.holdsOnRecord(ctx, userId);/? null : AppClaim.holdsOnRecord(ctx, userId); if (onRecord == null \&\& claims != null) onRecord = new java.util.ArrayList<>(claims.keySet());/'
  # NWP-20270103-11: the holder's half of remote release.
  R=src/com/nowhere/chooser/ReleaseHonour.java
  mutate "RH1 IN_USE ignored"                                                 $R '/if (last != null \&\& last.resumed) return Verdict.IN_USE;/d'
  mutate "RH2 the landed comparison is > instead of >="                       $R 's/last.wallMs >= landedS \* 1000L/last.wallMs > landedS * 1000L/'
  mutate "RH3 landed 0 is honoured"                                           $R 's/if (!clean || landedS <= 0) return Verdict.UNSAVED;/if (!clean || landedS < 0) return Verdict.UNSAVED;/'
  mutate "RH4 releaseAll in place of release"                                 $S 's/AppHeld.release(ctx, pkg);/AppHeld.releaseAll(ctx);/'
  mutate "RH5 the honour step runs after AppHeld.refresh"                     $S '/static void claimsCycle(/,/^    }$/{/^ *honourReleaseAsks(ctx);$/d;s/^\( *\)AppHeld.refresh(ctx);$/&\n\1honourReleaseAsks(ctx);/}'
  mutate "RH6 clean ignored"                                                  $R 's/if (!clean || landedS <= 0) return Verdict.UNSAVED;/if (landedS <= 0) return Verdict.UNSAVED;/'
  mutate "RH7 clean parsed as startsWith(\"OK\")"                             $R 's/return "OK".equals(reply);/return reply != null \&\& reply.startsWith("OK");/'
  # NWP-20270103-10: the release ask.
  R=src/com/nowhere/chooser/ReleaseAsk.java
  P=src/com/nowhere/chooser/ProfileActivity.java
  mutate "RA1 withAsk refreshes a live ask (R1)"                              $R 's/if (at == null || nowS - at >= TTL_S) asks.put(pkg, nowS);/asks.put(pkg, nowS);/'
  mutate "RA2 the 2*TTL prune removed (R2)"                                   $R '/asks.values().removeIf(at -> nowS - at > 2 \* TTL_S);/d'
  mutate "RA3 completed reads a null record as empty (R5)"                    $R 's/if (claimed == null) return out;/if (claimed == null) claimed = java.util.Collections.emptySet();/'
  mutate "RA4 the TTL made 7200 (R4)"                                         $R 's/static final long TTL_S = 3600;/static final long TTL_S = 7200;/'
  mutate "RA5 the completion reads claimedElsewhere (P-RA2)"                  $S 's/java.util.Set<String> claimed = claims == null ? null : claims.keySet();/java.util.Set<String> claimed = AppClaim.claimedElsewhere(ctx);/'
  mutate "RA6 the Ask writes the list on the UI thread (P-RA1)"               $P '/private void askRelease(/,/^    }$/{s/^        new Thread(() -> {$/        Runnable work = () -> {/;s/}, "nowhere-relask").start();/}; work.run();/}'
  mutate "RA7 the claims cycle completes the asks before announceHolds (P-RA2)" $S '/static void claimsCycle(/,/^    }$/{/^ *completeReleaseAsks(ctx, userId);$/d;s/^\( *\)announceHolds(ctx, userId, applied);$/\1completeReleaseAsks(ctx, userId);\n&/}'
  mutate "RA8 the parse drops the 300 s future limit (R3)"                    $R 's/if (future \&\& at > nowS + FUTURE_S) continue;//'
  mutate "RA9 completed counts a lapsed ask (R5)"                             $R 's/if (nowS - e.getValue() < TTL_S \&\& !claimed.contains/if (!claimed.contains/'
  mutate "RA10 a failed post still drops the ask (E4)"                        $S '/static void completeReleaseAsks(/,/^    }$/{s/^\( *\)if (label != null) {$/\1text = ReleaseAsk.without(text, pkg); writeNoticed(f, text);\n\1if (label != null) {/}'
  mutate "RA11 the parse keeps the latest duplicate (R3)"                     $R 's/if (old == null || at < old) out.put(pkg, at);/out.put(pkg, at);/'
  mutate "RA12 a receipt that still lists the app completes it (E7, RF-001)"   $S 's/if (onRecord.contains(pkg) || AppClaim.heldNow(ctx, userId, pkg)) it.remove();/if (AppClaim.heldNow(ctx, userId, pkg)) it.remove();/'
  mutate "RA13 an app still suspended here completes (E8, RF-001)"            $S 's/if (onRecord.contains(pkg) || AppClaim.heldNow(ctx, userId, pkg)) it.remove();/if (onRecord.contains(pkg)) it.remove();/'
  mutate "RA14 an unreadable receipt reads as empty (E9, RF-001)"             $S 's/if (onRecord == null) completed.clear();/if (onRecord == null) onRecord = new java.util.ArrayList<>();/'
  mutate "RA15 the asks are read line by line (E10, RF-002)"                  $S '/static String readReleaseAsks(/,/^    }$/{s/return new String(java.nio.file.Files.readAllBytes(f.toPath()), java.nio.charset.StandardCharsets.UTF_8);/StringBuilder b = new StringBuilder(); try (java.io.BufferedReader r = java.nio.file.Files.newBufferedReader(f.toPath())) { String ln; while ((ln = r.readLine()) != null) b.append(ln).append((char) 10); } return b.toString();/}'
  mutate "RA16 the screen reads the asks line by line (P-RA1, RF-002)"        $P 's/asksBox.set(CredentialService.readReleaseAsks(/asksBox.set(AppHeld.readText(/'
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
