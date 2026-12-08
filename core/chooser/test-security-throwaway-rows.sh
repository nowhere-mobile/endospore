#!/usr/bin/env bash
# test-security-throwaway-rows.sh [--mutate] -- a throwaway's Security screen lists no standby or wipe control and
# says it runs on the standard times; an offline stored session keeps both.
#
# WHY THIS IS COMMITTED. Backlog row "A throwaway session's Security screen offers "Auto standby when idle" and
# "Auto-wipe when left locked", but changing either does nothing" (NWP-20261112-22 builds the throwaway half). The
# gate reads both values only at sign-in (ChooserActivity.applyRoamedPrefs) and a throwaway is never signed into
# again, so the two pickers saved a choice nothing read. An OFFLINE sign-in of a stored profile reports LOCAL too,
# so the guard is `local && !offlineSession`, the Profile menu's rule.
# NWP-20261213-06 moved these rows into Settings (docs/product-decisions.md 2026-11-20): the rules into SettingsRows,
# the rows into ProfileActivity.showSettings and its pages showStandbyWipe and showPassKeyPin. Pinned there:
#   s1 SettingsRows.throwaway is `local(sessionType) && !offline`, and local is "LOCAL".equals(sessionType);
#   s2 Settings adds "Standby and auto-wipe" (showStandbyWipe) only under SettingsRows.standby, which is !throwaway,
#      and that page adds "Auto standby when idle" (showIdlePicker) under no `if`;
#   s3 the page adds "Auto-wipe when left locked" (showWipePicker) under no `if`;
#   s4 the "Always-on VPN" row (label and showVpnPicker action) is under SettingsRows.vpn, which is `true`;
#   s5 the note "This session isn't saved, so it uses the standard standby and wipe times." is set once, only under
#      SettingsRows.throwawayNote (throwaway), MUTED at 13 sp and added to the screen, between the Security card and
#      the Preferences card;
#   s6 Change passphrase (changePass: `!local && hasName`), Use a security key, Session PIN (showPassKeyPin) and Tie
#      to this phone (showSettings) keep their guards, each `!local`, and so does the page's own row (passKeyPin).
# All in FUNCTIONAL form: comments are stripped (string literals kept, they are what is matched) before any match,
# and the method and every `if` span are found by string-aware bracket matching. python3 is required and the suite
# FAILS without it.
#
# Mutants (each must be CONVICTED under every shell found of bash, sh, dash, mksh; one that does not apply is a
# failure): M1 the Standby and auto-wipe row's guard removed (s2); M2 SettingsRows.standby always true (s2); M3 the
# VPN row guarded by tie (s4); M4 the note's condition inverted (s5); M5 the note's text changed (s5); M6
# `&& !offline` dropped from SettingsRows.throwaway (s1).
#
#   bash test-security-throwaway-rows.sh            # the pins
#   bash test-security-throwaway-rows.sh --mutate   # ... plus the mutants
# Override the sources with SECROWS_PA and SECROWS_SR.

HERE=$(cd "$(dirname "$0")" && pwd) || exit 2
PA=${SECROWS_PA:-$HERE/src/com/nowhere/chooser/ProfileActivity.java}
SR=${SECROWS_SR:-$HERE/src/com/nowhere/chooser/SettingsRows.java}
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 is required"; exit 2; }

cat > "$W/scan.py" <<'PYEOF'
import re, sys, os

NOTE = "This session isn't saved, so it uses the standard standby and wipe times."

def lit_end(src, i):
    """Index just past the string/char literal opening at i."""
    if src[i:i+3] == '"""':
        j = src.find('"""', i + 3); return len(src) if j < 0 else j + 3
    c = src[i]; j = i + 1
    while j < len(src) and src[j] != c:
        j += 2 if src[j] == '\\' else 1
    return j + 1

def strip(src):
    """Comments out, literals kept verbatim."""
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

def stmt_end(code, i):
    """Index of the `;` ending the statement starting at i (depth 0)."""
    d = 0; j = i
    while j < len(code):
        ch = code[j]
        if ch in '"\'': j = lit_end(code, j); continue
        if ch in '({[': d += 1
        elif ch in ')}]': d -= 1
        elif ch == ';' and d == 0: return j
        j += 1
    return -1

def norm(s): return re.sub(r'\s+', '', s)

def ifs(code):
    """(normalised condition, start, end) of every `if (...)` span: its braced block or its single statement."""
    res = []
    for m in re.finditer(r'\bif\s*\(', code):
        po = m.end() - 1; pc = match(code, po, '(', ')')
        if pc < 0: continue
        k = pc + 1
        while k < len(code) and code[k].isspace(): k += 1
        e = match(code, k, '{', '}') if code[k:k+1] == '{' else stmt_end(code, k)
        if e > 0: res.append((norm(code[po+1:pc]), k, e))
    return res

def guards(spans, i):
    return [s for s in spans if s[1] <= i <= s[2]]

def innermost(spans, i):
    g = guards(spans, i)
    return min(g, key=lambda s: s[2] - s[1]) if g else None

def method(code, name):
    m = re.search(r'private\s+void\s+' + name + r'\s*\(\s*\)\s*\{', code)
    if not m: return None
    o = m.end() - 1; e = match(code, o, '{', '}')
    return None if e < 0 else code[o + 1:e]

def rules(code):
    """SettingsRows: rule name -> its normalised return expression."""
    out = {}
    for m in re.finditer(r'static\s+boolean\s+(\w+)\s*\([^)]*\)\s*\{', code):
        o = m.end() - 1; e = match(code, o, '{', '}')
        if e < 0: continue
        r = re.fullmatch(r'\s*return\s+(.*?);\s*', code[o + 1:e], re.S)
        if r: out[m.group(1)] = norm(r.group(1))
    return out

RULE_ARGS = 'st,offline,hasName'

def check(pa, sr):
    code = strip(open(pa, encoding='utf-8').read())
    rcode = strip(open(sr, encoding='utf-8').read())
    body = method(code, 'showSettings'); page = method(code, 'showStandbyWipe'); pkp = method(code, 'showPassKeyPin')
    if body is None: print('CONTROL: showSettings not found'); return 2
    if page is None: print('CONTROL: showStandbyWipe not found'); return 2
    if pkp is None: print('CONTROL: showPassKeyPin not found'); return 2
    rl = rules(rcode)
    spans = ifs(body); pspans = ifs(page); kspans = ifs(pkp)
    res = {}

    def row(src, sp, label, action, want):
        """The row's label and its action are each added once in src, and each sits innermost under `want`
        (None = no if)."""
        fl = []
        for tok in ('labels.add("%s")' % label, 'actions.add(()->%s())' % action):
            hits = [mm.start() for mm in re.finditer(r'\s*'.join(map(re.escape, tok)), src)]
            if len(hits) != 1: fl.append('%s appears %d times, want 1' % (tok, len(hits))); continue
            g = innermost(sp, hits[0])
            if want is None:
                if guards(sp, hits[0]): fl.append('%s is under if (%s)' % (tok, g[0]))
            elif g is None: fl.append('%s is unconditional, want if (%s)' % (tok, want))
            elif g[0] != want: fl.append('%s is under if (%s), want if (%s)' % (tok, g[0], want))
        return fl

    def rule(name, want):
        got = rl.get(name)
        if got != want: return ['SettingsRows.%s returns <%s>, want <%s>' % (name, got, want)]
        return []

    # s1 the throwaway test: LOCAL and not offline, and local is "LOCAL".equals(sessionType)
    fl = rule('throwaway', 'local(sessionType)&&!offline') + rule('local', '"LOCAL".equals(sessionType)')
    res['s1'] = fl
    # s2/s3 the idle and wipe rows: on the Standby and auto-wipe page, which Settings adds only under the standby rule
    fl = row(body, spans, 'Standby and auto-wipe', 'showStandbyWipe', 'SettingsRows.standby(%s)' % RULE_ARGS)
    fl += rule('standby', '!throwaway(sessionType,offline)')
    res['s2'] = fl + row(page, pspans, 'Auto standby when idle', 'showIdlePicker', None)
    res['s3'] = row(page, pspans, 'Auto-wipe when left locked', 'showWipePicker', None)
    # s4 the VPN row: under the vpn rule, which holds for every session
    res['s4'] = row(body, spans, 'Always-on VPN', 'showVpnPicker', 'SettingsRows.vpn(%s)' % RULE_ARGS) + rule('vpn', 'true')
    # s5 the note
    fl = rule('throwawayNote', 'throwaway(sessionType,offline)')
    lit = '"' + NOTE.replace('\\', '\\\\').replace('"', '\\"') + '"'
    hits = [mm.start() for mm in re.finditer(re.escape(lit), body)]
    want = 'SettingsRows.throwawayNote(%s)' % RULE_ARGS
    if len(hits) != 1: fl.append('the note text appears %d times, want 1' % len(hits))
    else:
        h = hits[0]
        sm = re.search(r'(\w+)\s*\.\s*setText\s*\(\s*$', body[:h])
        g = innermost(spans, h)
        if not sm: fl.append('the note text is not the argument of a .setText(')
        if g is None: fl.append('the note is unconditional, want if (%s)' % want)
        elif g[0] != want: fl.append('the note is under if (%s), want if (%s)' % (g[0], want))
        if sm and g is not None:
            v = re.escape(sm.group(1)); blk = norm(body[g[1]:g[2] + 1])
            if not re.search(v + r'\.setTextSize\(TypedValue\.COMPLEX_UNIT_SP,13\);', blk): fl.append('the note is not 13 sp')
            if not re.search(v + r'\.setTextColor\(MUTED\);', blk): fl.append('the note is not MUTED')
            if not re.search(r'll\.addView\(' + v + r'[,)]', blk): fl.append('the note is never added to the screen')
            # NWP-20261220-13: the two cards are settingsCard (an icon and a second line per row).
            sc = body.find('settingsCard(ll, "Security"'); pc = body.find('settingsCard(ll, "Preferences"')
            if sc < 0 or pc < 0: fl.append('control: the Security or Preferences settingsCard( is missing')
            elif not (sc < g[1] and g[2] < pc): fl.append('the note block is not between the Security and the Preferences card')
    res['s5'] = fl
    # s6 the other Security rows keep their guards
    fl = row(pkp, kspans, 'Use a security key', 'showAddSecurityKey', 'SettingsRows.securityKey(%s)' % RULE_ARGS)
    fl += row(pkp, kspans, 'Session PIN', 'showSessionPin', 'SettingsRows.pin(%s)' % RULE_ARGS)
    fl += row(body, spans, 'Tie to this phone', 'showPhoneTie', 'SettingsRows.tie(%s)' % RULE_ARGS)
    for r in ('securityKey', 'pin', 'tie', 'passKeyPin'): fl += rule(r, '!local(sessionType)')
    fl += rule('changePass', '!local(sessionType)&&hasName')
    fl += row(body, spans, 'Passphrase, key and PIN', 'showPassKeyPin', 'SettingsRows.passKeyPin(%s)' % RULE_ARGS)
    cp = [mm.start() for mm in re.finditer(re.escape('labels.add("Change passphrase")'), pkp)]
    ca = [mm.start() for mm in re.finditer(r'actions\.add\(\s*\(\s*\)\s*->\s*showChangePass\s*\(\s*name\s*\)\s*\)', pkp)]
    for what, hs in (('Change passphrase label', cp), ('showChangePass(name) action', ca)):
        if len(hs) != 1: fl.append('%s appears %d times, want 1' % (what, len(hs))); continue
        g = innermost(kspans, hs[0])
        if g is None or g[0] != 'SettingsRows.changePass(%s)' % RULE_ARGS:
            fl.append('%s is under if (%s), want if (SettingsRows.changePass(...))' % (what, g[0] if g else 'nothing'))
    res['s6'] = fl

    bad = 0
    for k in ('s1', 's2', 's3', 's4', 's5', 's6'):
        if res[k]:
            for f in res[k]: print('FAIL %s: %s' % (k, f))
            bad = 1
        else: print('ok   %s' % k)
    return bad

def sub1(t, old, new):
    if t.count(old) != 1: return None
    return t.replace(old, new)

def mutate(q, pa, sr, out_pa, out_sr):
    t = open(pa, encoding='utf-8').read(); r = open(sr, encoding='utf-8').read(); n = t; m = r
    if q == 'M1':
        n = sub1(t, 'if (SettingsRows.standby(st, offline, hasName)) { labels.add("Standby and auto-wipe");',
                 '{ labels.add("Standby and auto-wipe");')
    elif q == 'M2':
        # NWP-20261122-22: anchored on the next rule's comment, "Always-on VPN"; the one it named ("Accessibility and
        # usage access", SettingsRows.carriedAccess) is gone.
        m = sub1(r, '        return !throwaway(sessionType, offline);\n    }\n\n    /** "Always-on VPN"',
                 '        return true;\n    }\n\n    /** "Always-on VPN"')
    elif q == 'M3':
        n = sub1(t, 'if (SettingsRows.vpn(st, offline, hasName)) { labels.add("Always-on VPN");',
                 'if (SettingsRows.tie(st, offline, hasName)) { labels.add("Always-on VPN");')
    elif q == 'M4':
        n = sub1(t, 'if (SettingsRows.throwawayNote(st, offline, hasName)) {', 'if (!SettingsRows.throwawayNote(st, offline, hasName)) {')
    elif q == 'M5':
        n = sub1(t, 'so it uses the standard standby and wipe times."', 'so it uses the default standby and wipe times."')
    elif q == 'M6':
        m = sub1(r, 'return local(sessionType) && !offline;', 'return local(sessionType);')
    if n is None or m is None or (n == t and m == r): return 2
    open(out_pa, 'w', encoding='utf-8').write(n)
    open(out_sr, 'w', encoding='utf-8').write(m)
    return 0

if __name__ == '__main__':
    try:
        if sys.argv[1] == 'check': rc = check(sys.argv[2], sys.argv[3])
        else: rc = mutate(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6])
    except Exception as e:   # a scanner crash is BROKEN (2), never a conviction (1)
        print('CONTROL: scanner error: %r' % (e,)); rc = 2
    sys.exit(rc)
PYEOF

if [ "$1" = "--check-only" ]; then
  python3 -I "$W/scan.py" check "$2" "$3"
  exit $?
fi

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "FAIL: no shell found"; exit 2; }
BAD=0

[ -r "$PA" ] || { echo "FAIL: cannot read $PA"; exit 2; }
[ -r "$SR" ] || { echo "FAIL: cannot read $SR"; exit 2; }

out=$(python3 -I "$W/scan.py" check "$PA" "$SR" 2>&1); rc=$?
echo "$out"
[ $rc -eq 0 ] || BAD=1
for s in $SHELLS; do
  o=$("$s" "$0" --check-only "$PA" "$SR" 2>&1); r=$?
  if [ $r -eq 0 ]; then echo "ok   under $s"; else echo "FAIL under $s (rc=$r)"; BAD=1; fi
done

if [ "$1" = "--mutate" ] && [ $BAD -eq 0 ]; then
  for q in M1 M2 M3 M4 M5 M6; do
    f=$(mktemp -p "$W") || exit 2
    g=$(mktemp -p "$W") || exit 2
    python3 -I "$W/scan.py" mut "$q" "$PA" "$SR" "$f" "$g"; mrc=$?
    if [ $mrc -ne 0 ]; then echo "BROKEN $q: mutant did not apply"; BAD=1; continue; fi
    for s in $SHELLS; do
      o=$("$s" "$0" --check-only "$f" "$g" 2>&1); r=$?
      if [ $r -eq 1 ]; then echo "convicted $q under $s"
      else echo "NOT CONVICTED $q under $s (rc=$r)"; BAD=1; fi
    done
  done
fi

if [ $BAD -eq 0 ]; then echo "PASS"; exit 0; fi
echo "FAILED"; exit 1
