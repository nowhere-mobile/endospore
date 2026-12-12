// nowhere_db_fix -- the fixed database repairs roamd and the gate used to shell out to /system/bin/sqlite3
// for. Sibling of nowhere_seed_home, and it exists for the same reason that tool does (DIA-20260810-01):
// sqlite3 is a USERDEBUG-ONLY binary, so every one of these repairs silently never ran on a `user` build
// while working on lynx, the one device built userdebug.
//
// The account casualty is what surfaced it (#732, DIA-20260817-01): acct_reload's strip of stale
// auth_uid_for_type meta was one of these dead call sites, and without it AccountManagerService's
// validateAccountsInternal DESTRUCTIVELY DELETES the roamed Google account -- proven by same-device
// same-profile A/B on frankel (userdebug-relocked roams; user destroys) and by the device's own issue
// report: `nowhere_roamd.sh[2985]: sqlite3: inaccessible or not found`. THAT repair moved in-process into
// the AMS reload-user patch (endospore-ams-account-reload.sh), where the db already lives; this tool takes
// the four script-side survivors.
//
// Same design contract as nowhere_seed_home: a general SQL shell is a capability a hardened release image
// must not contain, so this binary accepts NO SQL from its caller -- subcommands are fixed statements,
// numeric arguments are validated as numbers, and table names (telscrub only) are validated as bare
// identifiers before being quoted. file_contexts labels it nowhere_exec, same as seed_home, so only the
// privileged daemons may exec it.
//
// One deliberate improvement over the sqlite3 call sites: every connection sets busy_timeout=4000. The old
// CLI calls for the launcher and MMS repairs set NO timeout, so a repair racing a live provider write could
// return SQLITE_BUSY and silently no-op even on userdebug. (The gate's janitor already set it per
// invocation because each CLI run was a fresh process; here one PRAGMA per open suffices -- the setting is
// per-connection, and each subcommand is one connection.)
//
// Usage:
//   nowhere_db_fix launcher-relabel <launcher.db> <serial>
//       UPDATE favorites SET profileId=<serial>
//       Roamed favorites carry the previous session's user serial; Launcher3 drops rows whose profileId it
//       does not recognise, so without this the restored home layout is invisible. (roamd, at restore.)
//   nowhere_db_fix launcher-widgets <launcher.db>
//       UPDATE favorites SET restored=15 WHERE itemType=4
//       Marks roamed widgets as pending so Launcher3's WidgetInflater self-heal re-binds them. (roamd.)
//   nowhere_db_fix mms-remap <mmssms.db> <uid>
//       Rewrites part._data paths that point into a PREVIOUS user's telephony dir so restored MMS
//       attachments resolve under the current user. (roamd, at restore; best-effort.)
//   nowhere_db_fix telscrub <db> <table>...
//       DELETE FROM "<table>" for each named table (missing tables are skipped, never abort the batch --
//       legacy schemas lack attachments/drm), then VACUUM so the freed pages are actually overwritten, then
//       a WAL checkpoint(TRUNCATE) so a WAL-mode db does not keep the old pages under the rewrite.
//       Table names must be bare identifiers. (the gate's boot janitor; crash-residue backstop.)
//   nowhere_db_fix accounts-count <accounts_ce.db>
//       Prints the number of rows in `accounts`, or -1 when the table cannot be read. (roamd, the #sys seal guard.)
//   nowhere_db_fix accounts-google <accounts_ce.db>
//       Line 1: the number of rows in `accounts` (every type). Then, in _id order, one line per com.google row:
//       its name, or `?` when the name is NULL, empty, or holds a byte below 0x20 or 0x7f. Read-only. roamd
//       hashes the names into the account arrival record at placement (NWP-20261104-05; #743, dn-1025 #2).
//   nowhere_db_fix calllog-ended-after <calllog.db> <ms>
//       Prints the number of `calls` rows whose estimated end (the creation time plus the connected seconds) is
//       strictly later than <ms> (wall-clock milliseconds, ASCII digits only), or -1 when the table cannot be read.
//       Read-only. roamd runs it on a COPY of calllog.db and its -wal, never on the live provider's file: the
//       sign-out seal's evidence line for an owner's call that ends during the seal (NWP-20261206-21; F11's row,
//       "An owner's own call that ends during the logoff seal is destroyed with the user").
//   nowhere_db_fix calllog-rows <calllog.db>
//       Reads `calls` in _id order and prints one line per row, six TAB-separated fields:
//         <number> TAB <date> TAB <duration> TAB <type> TAB <new> TAB <is_read> LF
//       number: the column's bytes as stored (text or blob) as lower-case hex, `x` when empty, `-` when NULL.
//       The other five: the integer in decimal (a leading `-` when negative), `-` when NULL, `?` for any other
//       storage class (never coerced). Then one line `end <n>`, n the number of row lines printed; a reader that
//       does not see it, or sees another count, treats the output as unread.
//       Read-only, and it prints call data only to its caller's pipe, never to a log. roamd runs it on a COPY of
//       calllog.db and its -wal, as for calllog-ended-after: closing the last connection checkpoints a -wal into
//       its db. Convergence slice 3, the call-log base table built at sign-in before the user is switched in
//       (NWP-20261217-04; docs/multi-device-convergence.md section 5.3, identity in section 6.3: number, date,
//       duration and type as stored; new and is_read are mutable state, not identity).
//   nowhere_db_fix sms-rows <mmssms.db>
//       Reads `sms` in _id order (every type: inbox, sent, draft, outbox ...), then `pdu` in _id order, and prints
//       one line per row, TAB-separated:
//         s TAB <type> TAB <address> TAB <date> TAB <date_sent> TAB <body> TAB <read> TAB <seen> TAB <locked> LF
//         m TAB <m_id> TAB <msg_box> TAB <date> TAB <date_sent> TAB <read> TAB <seen> TAB <locked> TAB <addrs> TAB <texts> TAB <media> LF
//       then one line `end <n>`, n the number of s and m lines printed; a reader that does not see it, or sees
//       another count, treats the output as unread.
//       address, body, m_id: calllog-rows' number rule (the stored bytes as lower-case hex, `x` when empty, `-` when
//       NULL). The integers: calllog-rows' integer rule (decimal, `-` when NULL, `?` for any other storage class,
//       never coerced). addrs: the pdu's `addr` rows (msg_id = the pdu's _id), each as the token <type>:<address>
//       (type by the integer rule, address by the hex rule), the tokens sorted by their bytes (strcmp) whatever
//       order the rows come in, joined by `,`; `.` when the pdu has none. texts: the `text` of the pdu's `part`
//       rows (mid = the pdu's _id) whose ct is exactly `text/plain`, in seq then _id order, each by the hex rule,
//       joined by `,`; `.` when none. media: the number of the pdu's `part` rows whose ct is neither `text/plain`
//       nor `application/smil` (a NULL ct counts), in decimal; the attachment bytes are not read.
//       Read-only (the db is opened read-only), and it prints message data only to its caller's pipe, never to a
//       log; stderr carries the op name and SQLite's error text, never a field. roamd runs it on a COPY of
//       mmssms.db and its -wal, as for calllog-rows: closing the last connection checkpoints a -wal into its db.
//       Convergence slice 4, the SMS and MMS base table built at sign-in before the user is switched in
//       (NWP-20261224-01; docs/multi-device-convergence.md section 5.3, identity in section 6.3: for an SMS type,
//       address, date, date_sent and body; for an MMS m_id, msg_box, date, date_sent, its addr rows and its text
//       parts; read, seen and locked are mutable state, not identity).
//   nowhere_db_fix contacts-rows <contacts2.db>
//       Reads `raw_contacts` in _id order and prints one line per LOCAL raw contact, six TAB-separated fields, each
//       followed by that raw contact's d lines (NWP-20261227-03), seventeen TAB-separated fields:
//         c TAB <nid> TAB <version> TAB <deleted> TAB <rows> TAB <bytes> LF
//         d TAB <mimetype> TAB <data1> TAB ... TAB <data15> LF
//       A raw contact is LOCAL when its account (raw_contacts.account_id -> accounts._id) has account_type NULL, the
//       AOSP device account. Every other raw contact, an unknown account included, is a synced-account row
//       (docs/multi-device-convergence.md section 8.3): it is counted and never printed.
//       nid: data1 of the raw contact's one data row of MIME type `vnd.android.cursor.item/vnd.nowhere.id`, as
//       calllog-rows prints its number (lower-case hex, `x` when empty, `-` when NULL); `-` also when there is no
//       such row, `+` when there is more than one. version, deleted: as calllog-rows' integer fields.
//       rows: the raw contact's data rows other than the private one. bytes: over those rows, the byte length of the
//       mimetype string plus data1..data15, each as length(CAST(x AS BLOB)), NULL as 0: the size a `#rec` contact
//       record would carry.
//       d: one line per data row of the raw contact that two phones holding the contact print alike: the mimetype
//       STRING (mimetypes.mimetype by the row's mimetype_id, which is local to the provider) and data1..data15, each
//       by the number rule (lower-case hex, `x` when empty, `-` when NULL), never _id, raw_contact_id, data_version,
//       is_primary or another column local to the provider. Left out: the private id row, and every
//       `vnd.android.cursor.item/group_membership` row (its data1 is a `groups` row id). A
//       `vnd.android.cursor.item/photo` row prints data14 (its photo file id) as `-`; its data15 (the thumbnail) prints
//       like any field. A raw contact's d lines are sorted by their printed bytes (strcmp, in C), duplicates kept.
//       rows and bytes are not changed by these two rules: they still measure every stored row but the private one.
//       Then one line `end <n> <synced>`, n the number of c lines printed (d lines are not counted) and synced the
//       number of non-local raw contacts; a reader that does not see it, or sees another count, treats the output as
//       unread.
//       Read-only, and it prints contact data only to its caller's pipe, never to a log. Its caller runs it on a COPY
//       of contacts2.db and its -wal, as for calllog-rows. Convergence slice 5, the contacts base table: identity C1
//       (NWP-20261224-05; docs/multi-device-convergence.md section 8), and since NWP-20261227-03 the d lines, the
//       value the agent digests to compare one contact across phones (section 8.2). Nothing in this tool mints the
//       id or writes the provider.
//   nowhere_db_fix calendar-rows <calendar.db>
//       Reads the events of every LOCAL calendar (Calendars.account_type exactly `LOCAL`, byte for byte: the type
//       CalendarContract.ACCOUNT_TYPE_LOCAL names and the chooser's own "Imported" calendar uses) in Events._id
//       order, and prints one line per event, twenty TAB-separated fields:
//         e TAB <uid2445> TAB <deleted> TAB <title> TAB <eventLocation> TAB <description> TAB <dtstart> TAB <dtend>
//           TAB <duration> TAB <eventTimezone> TAB <eventEndTimezone> TAB <allDay> TAB <rrule> TAB <rdate>
//           TAB <exrule> TAB <exdate> TAB <availability> TAB <accessLevel> TAB <reminders> TAB <attendees> LF
//       Text columns (uid2445, title, eventLocation, description, duration, eventTimezone, eventEndTimezone, rrule,
//       rdate, exrule, exdate) follow calllog-rows' number rule: lower-case hex, `x` when empty, `-` when NULL. The
//       integer columns (deleted, dtstart, dtend, allDay, availability, accessLevel) follow its integer rule: decimal,
//       `-` when NULL, `?` for any other storage class.
//       reminders: the event's Reminders rows as `<minutes>:<method>` (the integer rule), sorted by bytes (strcmp)
//       and joined by `,`; `.` when there are none.
//       attendees: the event's Attendees rows as
//       `<attendeeEmail>:<attendeeName>:<attendeeRelationship>:<attendeeType>:<attendeeStatus>` (email and name by
//       the hex rule, the other three by the integer rule), sorted by bytes and joined by `,`; `.` when none.
//       Then one line `end <n> <synced>`: n the number of event lines printed, synced the number of events of every
//       other calendar. Those are synced-account rows (section 8.3): counted, never printed. A reader that does not
//       see the `end` line treats the output as unread.
//       Read-only, and it prints calendar data only to its caller's pipe, never to a log. The caller runs it on a
//       COPY of calendar.db and its -wal, as for calllog-rows: closing the last connection checkpoints a -wal into
//       its db. Convergence slice 5, the calendar's base table (NWP-20261224-06; docs/multi-device-convergence.md
//       section 8: the event's identity is UID_2445, section 8.1; its digest covers these columns, reminders and
//       attendees, section 8.2). A later digest input is a new digest version, not a silent change.
//
// Exit codes are DISTINCT so the callers can log a truthful reason (the whole lesson of the sqlite3 era was
// silent failure):
//   0  done (rows-changed count on stdout; telscrub prints tables-cleared count)
//   2  bad usage / invalid argument
//   3  cannot open the database
//   6  a database error while writing (telscrub: the VACUUM or the closing WAL checkpoint failed), or while
//      reading (accounts-count / accounts-google / calllog-ended-after / calllog-rows / sms-rows / contacts-rows /
//      calendar-rows: the table cannot be read; calllog-rows, sms-rows, contacts-rows and calendar-rows then print
//      nothing on stdout when a statement cannot be prepared, and no `end` line when a step fails after some rows
//      were printed). calendar-rows also exits 6 when
//      it cannot allocate memory for an event's reminders or attendees, with no `end` line.
//
// media-remap and media-insert, which wrote MediaProvider's database, are deleted (NWP-20261208-07;
// docs/product-decisions.md, 2026-11-10): nothing in a sign-in writes that database. Either name now exits 2.

#include <ctype.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <sqlite3.h>

static int open_db(const char *path, sqlite3 **db) {
    if (sqlite3_open_v2(path, db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        fprintf(stderr, "nowhere_db_fix: cannot open %s: %s\n", path, *db ? sqlite3_errmsg(*db) : "?");
        if (*db) sqlite3_close(*db);
        return -1;
    }
    // Per-connection, so once is enough (unlike the old per-process sqlite3 CLI calls). A live provider
    // holding the write lock makes us wait up to 4s and then fail LOUDLY instead of no-opping.
    sqlite3_exec(*db, "PRAGMA busy_timeout=4000;", NULL, NULL, NULL);
    return 0;
}

static int parse_ll(const char *s, long long *out) {
    char *end = NULL;
    if (!s || !*s) return -1;
    *out = strtoll(s, &end, 10);
    return (end && *end == '\0') ? 0 : -1;
}

// A bare SQL identifier: [A-Za-z_][A-Za-z0-9_]*. Anything else is refused -- table names are the one place
// caller data reaches this binary, and the contract is that no caller input is ever interpretable as SQL.
static int ident_ok(const char *s) {
    if (!s || !(isalpha((unsigned char)*s) || *s == '_')) return 0;
    for (s++; *s; s++)
        if (!(isalnum((unsigned char)*s) || *s == '_')) return 0;
    return 1;
}

static int exec_fmt(sqlite3 *db, const char *what, const char *fmt, ...) {
    char sql[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(sql, sizeof(sql), fmt, ap);
    va_end(ap);
    // A cut statement never runs (NWP-20261129-01). The cast also catches a negative return.
    if ((size_t)n >= sizeof(sql)) {
        fprintf(stderr, "nowhere_db_fix: %s: statement too long\n", what);
        return -1;
    }
    char *err = NULL;
    if (sqlite3_exec(db, sql, NULL, NULL, &err) != SQLITE_OK) {
        fprintf(stderr, "nowhere_db_fix: %s: %s\n", what, err ? err : "?");
        sqlite3_free(err);
        return -1;
    }
    return 0;
}

// accounts-google's line rule (NWP-20261104-05): a name is printed only when it cannot split or forge a line --
// not NULL, not empty, no byte below 0x20 and no 0x7f. Anything else prints as `?`. UTF-8 (bytes >= 0x80) passes.
static int acct_name_printable(const unsigned char *s, int n) {
    if (!s || n <= 0) return 0;
    for (int i = 0; i < n; i++)
        if (s[i] < 0x20 || s[i] == 0x7f) return 0;
    return 1;
}

// calllog-rows' number field: the stored bytes as lower-case hex, so a TAB, LF or NUL inside cannot split a line or
// a field. The type is read BEFORE the bytes (a later sqlite3_column_type is undefined after a conversion).
static void put_hex_field(sqlite3_stmt *st, int col) {
    if (sqlite3_column_type(st, col) == SQLITE_NULL) {
        fputs("-", stdout); /* NULL number */
        return;
    }
    const unsigned char *b = sqlite3_column_blob(st, col);
    int n = sqlite3_column_bytes(st, col);
    if (!b || n <= 0) {
        fputs("x", stdout); /* zero bytes */
        return;
    }
    for (int i = 0; i < n; i++) printf("%02x", b[i]);
}

// calllog-rows' integer fields: decimal for an INTEGER, `-` for NULL, `?` for text, real or blob (never coerced).
static void put_int_field(sqlite3_stmt *st, int col) {
    switch (sqlite3_column_type(st, col)) {
    case SQLITE_INTEGER: printf("%lld", (long long)sqlite3_column_int64(st, col)); break;
    case SQLITE_NULL: fputs("-", stdout); break;
    default: fputs("?", stdout); break; /* not an integer */
    }
}

// sms-rows' token text by put_hex_field's rule (`-` NULL, `x` zero bytes, else lower-case hex), in a malloc'd string
// after the prefix <pre>; NULL when the allocation fails. The type is read before the bytes, as in put_hex_field.
static char *hex_token(sqlite3_stmt *st, int col, const char *pre) {
    int null = sqlite3_column_type(st, col) == SQLITE_NULL;
    const unsigned char *b = null ? NULL : sqlite3_column_blob(st, col);
    size_t n = null ? 0 : (size_t)sqlite3_column_bytes(st, col);
    size_t lp = strlen(pre);
    char *t = malloc(lp + (b && n > 0 ? 2 * n : 1) + 1);
    if (!t) return NULL;
    memcpy(t, pre, lp);
    char *p = t + lp;
    if (null) {
        *p++ = '-';
    } else if (!b || n == 0) {
        *p++ = 'x';
    } else {
        static const char hx[] = "0123456789abcdef";
        for (size_t i = 0; i < n; i++) {
            *p++ = hx[b[i] >> 4];
            *p++ = hx[b[i] & 15];
        }
    }
    *p = '\0';
    return t;
}

// sms-rows' addr token: <type>:<address>, the type by put_int_field's rule and the address by put_hex_field's.
static char *addr_token(sqlite3_stmt *st) {
    char ty[32];
    switch (sqlite3_column_type(st, 0)) {
    case SQLITE_INTEGER: snprintf(ty, sizeof(ty), "%lld:", (long long)sqlite3_column_int64(st, 0)); break;
    case SQLITE_NULL: snprintf(ty, sizeof(ty), "-:"); break;
    default: snprintf(ty, sizeof(ty), "?:"); break; /* addr type not an integer */
    }
    return hex_token(st, 1, ty);
}

// A growable list of malloc'd tokens (one pdu's addrs or texts).
struct toks {
    char **v;
    size_t n, cap;
};

static int toks_add(struct toks *l, char *t) {
    if (!t) return -1;
    if (l->n == l->cap) {
        size_t cap = l->cap ? l->cap * 2 : 8;
        char **v = realloc(l->v, cap * sizeof(*v));
        if (!v) {
            free(t);
            return -1;
        }
        l->v = v;
        l->cap = cap;
    }
    l->v[l->n++] = t;
    return 0;
}

static void toks_clear(struct toks *l) {
    for (size_t i = 0; i < l->n; i++) free(l->v[i]);
    l->n = 0;
}

static int tok_cmp(const void *a, const void *b) {
    return strcmp(*(char *const *)a, *(char *const *)b);
}

// sms-rows: one pdu's addr tokens (sorted by their bytes), its text/plain parts (seq, _id order) and its media part
// count, each child statement reset and bound to the pdu's _id. 0 when every step reached SQLITE_DONE; otherwise
// -1 with SQLite's message (or "out of memory") in err, taken before anything else can replace it.
static int pdu_children(sqlite3 *db, sqlite3_stmt *ad, sqlite3_stmt *tx, sqlite3_stmt *md, sqlite3_int64 id,
                        struct toks *addrs, struct toks *texts, long long *media, char *err, size_t errn) {
    int rc;
    toks_clear(addrs);
    toks_clear(texts);
    if (sqlite3_reset(ad) != SQLITE_OK || sqlite3_bind_int64(ad, 1, id) != SQLITE_OK ||
        sqlite3_reset(tx) != SQLITE_OK || sqlite3_bind_int64(tx, 1, id) != SQLITE_OK ||
        sqlite3_reset(md) != SQLITE_OK || sqlite3_bind_int64(md, 1, id) != SQLITE_OK)
        goto sqlerr;
    while ((rc = sqlite3_step(ad)) == SQLITE_ROW)
        if (toks_add(addrs, addr_token(ad)) != 0) goto oom;
    if (rc != SQLITE_DONE) goto sqlerr;
    if (addrs->n > 1) qsort(addrs->v, addrs->n, sizeof(*addrs->v), tok_cmp); /* sms-rows addr sort */
    while ((rc = sqlite3_step(tx)) == SQLITE_ROW)
        if (toks_add(texts, hex_token(tx, 0, "")) != 0) goto oom;
    if (rc != SQLITE_DONE) goto sqlerr;
    if (sqlite3_step(md) != SQLITE_ROW) goto sqlerr;
    *media = sqlite3_column_int64(md, 0);
    if (sqlite3_step(md) != SQLITE_DONE) goto sqlerr;
    return 0;
sqlerr:
    snprintf(err, errn, "%s", sqlite3_errmsg(db));
    return -1;
oom:
    snprintf(err, errn, "out of memory");
    return -1;
}

// Prints the tokens joined by `,`, or `.` when there are none.
static void toks_put(const struct toks *l) {
    if (l->n == 0) {
        fputs(".", stdout);
        return;
    }
    for (size_t i = 0; i < l->n; i++) {
        if (i) fputc(',', stdout);
        fputs(l->v[i], stdout);
    }
}

// calendar-rows' child lists (NWP-20261224-06): each reminder or attendee is encoded into a growing buffer by the
// same rules as put_hex_field and put_int_field, so no field is cut, whatever its length.
struct sbuf {
    char *p;
    size_t n, cap;
    int bad; /* an allocation failed: the buffer is unusable */
};

static void sb_put(struct sbuf *b, const char *s, size_t k) {
    if (b->bad) return;
    if (k > SIZE_MAX - b->n - 1) {
        b->bad = 1;
        return;
    }
    size_t need = b->n + k + 1;
    if (need > b->cap) {
        size_t nc = b->cap ? b->cap : 64;
        while (nc < need) nc = (nc > SIZE_MAX / 2) ? need : nc * 2;
        char *q = realloc(b->p, nc);
        if (!q) {
            b->bad = 1;
            return;
        }
        b->p = q;
        b->cap = nc;
    }
    memcpy(b->p + b->n, s, k);
    b->n += k;
    b->p[b->n] = '\0';
}

// put_hex_field's rule, into a buffer.
static void sb_hex(struct sbuf *b, sqlite3_stmt *st, int col) {
    static const char hx[] = "0123456789abcdef";
    if (sqlite3_column_type(st, col) == SQLITE_NULL) {
        sb_put(b, "-", 1);
        return;
    }
    const unsigned char *v = sqlite3_column_blob(st, col);
    int n = sqlite3_column_bytes(st, col);
    if (!v || n <= 0) {
        sb_put(b, "x", 1);
        return;
    }
    for (int i = 0; i < n; i++) {
        char two[2] = {hx[v[i] >> 4], hx[v[i] & 15]};
        sb_put(b, two, 2);
    }
}

// put_int_field's rule, into a buffer.
static void sb_int(struct sbuf *b, sqlite3_stmt *st, int col) {
    char num[32];
    switch (sqlite3_column_type(st, col)) {
    case SQLITE_INTEGER:
        snprintf(num, sizeof(num), "%lld", (long long)sqlite3_column_int64(st, col));
        sb_put(b, num, strlen(num));
        break;
    case SQLITE_NULL: sb_put(b, "-", 1); break;
    default: sb_put(b, "?", 1); break;
    }
}

struct slist {
    char **v;
    size_t n, cap;
};

static void slist_clear(struct slist *l) {
    for (size_t i = 0; i < l->n; i++) free(l->v[i]);
    l->n = 0;
}

static int slist_push(struct slist *l, char *s) {
    if (l->n == l->cap) {
        size_t nc = l->cap ? l->cap * 2 : 8;
        if (nc > SIZE_MAX / sizeof(*l->v)) return -1;
        char **q = realloc(l->v, nc * sizeof(*l->v));
        if (!q) return -1;
        l->v = q;
        l->cap = nc;
    }
    l->v[l->n++] = s;
    return 0;
}

// Whole encoded entries compared by bytes: the order every phone computes alike.
static int cmp_bytes(const void *a, const void *b) {
    return strcmp(*(char *const *)a, *(char *const *)b);
}

// One event's reminders or attendees: st bound to the event id, every row encoded as its ncol columns joined by `:`,
// the first nhex by the hex rule and the rest by the integer rule. 0, or -1 after one stderr line. st is reset on
// every return, so the next event can bind it again.
static int cal_list(sqlite3 *db, sqlite3_stmt *st, sqlite3_int64 id, int ncol, int nhex, struct slist *out) {
    slist_clear(out);
    if (sqlite3_bind_int64(st, 1, id) != SQLITE_OK) {
        fprintf(stderr, "calendar-rows: %s\n", sqlite3_errmsg(db));
        sqlite3_reset(st);
        return -1;
    }
    int rc;
    while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
        struct sbuf e = {0};
        for (int c = 0; c < ncol; c++) {
            if (c) sb_put(&e, ":", 1);
            if (c < nhex)
                sb_hex(&e, st, c);
            else
                sb_int(&e, st, c);
        }
        if (e.bad || !e.p || slist_push(out, e.p) != 0) {
            free(e.p);
            fprintf(stderr, "calendar-rows: out of memory\n");
            sqlite3_reset(st);
            return -1;
        }
    }
    if (rc != SQLITE_DONE) {
        fprintf(stderr, "calendar-rows: %s\n", sqlite3_errmsg(db));
        sqlite3_reset(st);
        return -1;
    }
    sqlite3_reset(st);
    return 0;
}

// The list as printed: the entries joined by `,`, or `.` when there are none. 0, or -1 when memory runs out.
static int cal_join(const struct slist *l, struct sbuf *b) {
    b->n = 0;
    if (b->p) b->p[0] = '\0';
    if (l->n == 0) sb_put(b, ".", 1);
    for (size_t i = 0; i < l->n; i++) {
        if (i) sb_put(b, ",", 1);
        sb_put(b, l->v[i], strlen(l->v[i]));
    }
    return b->bad ? -1 : 0;
}

int main(int argc, char **argv) {
    if (argc < 3) goto usage;
    const char *op = argv[1];
    sqlite3 *db = NULL;

    if (strcmp(op, "launcher-relabel") == 0) {
        long long serial;
        if (argc != 4 || parse_ll(argv[3], &serial) != 0) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        if (exec_fmt(db, "launcher-relabel",
                     "UPDATE favorites SET profileId=%lld;", serial) != 0) {
            sqlite3_close(db);
            return 6;
        }
        printf("%d\n", sqlite3_changes(db));
        sqlite3_close(db);
        return 0;
    }

    /* accounts-count <accounts_ce.db>: print the number of rows in `accounts`, or -1 if unreadable. #743:
     * roamd guarded the #sys seal with `[ ! -s accounts_ce.db ]`, but SQLite never shrinks a file when rows
     * are deleted -- measured on lynx: 12288 bytes with one account, 12288 with none -- so the guard could
     * only ever catch a MISSING file, never the case it was written for. A rowless db therefore sealed over a
     * good head and made the loss permanent: that is what turned #732 from a bad session into an
     * unrecoverable one. Lives here rather than in a shell sqlite3 call because `sqlite3` does not exist on a
     * `user` build -- the exact trap that caused #732 itself.
     *
     * Read-only: opens, counts, prints. Never writes, so it cannot damage the db it inspects. -1 distinguishes
     * "unreadable/no such table" from "zero rows"; conflating those is how a guard ends up refusing every seal
     * on an unrelated schema change. */
    if (strcmp(op, "accounts-count") == 0) {
        if (argc != 3) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM accounts;", -1, &st, NULL) != SQLITE_OK) {
            /* Trailing newline matters: roamd redirects our stderr into roam.log, and without it this ran
             * straight into the next line ("accounts-1" on lynx 2026081814) -- unreadable in a file that is
             * read by grepping. */
            fprintf(stderr, "accounts-count: %s\n", sqlite3_errmsg(db));
            printf("-1\n");
            sqlite3_finalize(st);
            sqlite3_close(db);
            return 6;
        }
        long long n = (sqlite3_step(st) == SQLITE_ROW) ? sqlite3_column_int64(st, 0) : -1;
        printf("%lld\n", n);
        sqlite3_finalize(st);
        sqlite3_close(db);
        return 0;
    }

    /* accounts-google <accounts_ce.db> (NWP-20261104-05; #743, dn-1025 #2): line 1 the total number of rows in
     * `accounts` (every type, the number accounts-count prints), then, in _id order, one line per com.google row:
     * its name, or `?` (acct_name_printable). roamd hashes those names into the arrival record at placement and
     * never logs or stores one. Read-only like accounts-count. BOTH statements are prepared before anything is
     * printed, so a prepare failure (no table, no `type` column) prints `-1` alone, as accounts-count does; a
     * step error exits 6 too, and roamd uses the output only on exit 0. */
    if (strcmp(op, "accounts-google") == 0) {
        if (argc != 3) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        sqlite3_stmt *tot = NULL, *goo = NULL;
        if (sqlite3_prepare_v2(db, "SELECT COUNT(*) AS total FROM accounts;", -1, &tot, NULL) != SQLITE_OK ||
            sqlite3_prepare_v2(db, "SELECT name FROM accounts WHERE type = 'com.google' ORDER BY _id;", -1, &goo,
                               NULL) != SQLITE_OK ||
            sqlite3_step(tot) != SQLITE_ROW) {
            fprintf(stderr, "accounts-google: %s\n", sqlite3_errmsg(db));
            printf("-1\n");
            sqlite3_finalize(tot);
            sqlite3_finalize(goo);
            sqlite3_close(db);
            return 6;
        }
        printf("%lld\n", sqlite3_column_int64(tot, 0));
        int rc;
        while ((rc = sqlite3_step(goo)) == SQLITE_ROW) {
            const unsigned char *nm = sqlite3_column_text(goo, 0);
            int n = sqlite3_column_bytes(goo, 0);
            if (acct_name_printable(nm, n)) {
                fwrite(nm, 1, (size_t)n, stdout);
                fputc('\n', stdout);
            } else {
                fputs("?\n", stdout);
            }
        }
        int bad = (rc != SQLITE_DONE);
        if (bad) fprintf(stderr, "accounts-google: %s\n", sqlite3_errmsg(db));
        sqlite3_finalize(tot);
        sqlite3_finalize(goo);
        sqlite3_close(db);
        return bad ? 6 : 0;
    }

    if (strcmp(op, "launcher-widgets") == 0) {
        if (argc != 3) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        if (exec_fmt(db, "launcher-widgets",
                     "UPDATE favorites SET restored=15 WHERE itemType=4;") != 0) {
            sqlite3_close(db);
            return 6;
        }
        printf("%d\n", sqlite3_changes(db));
        sqlite3_close(db);
        return 0;
    }

    if (strcmp(op, "mms-remap") == 0) {
        long long uid;
        if (argc != 4 || parse_ll(argv[3], &uid) != 0) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        // Byte-for-byte the statement roamd's sqlite3 call ran (DIA-20260812 MMS remap): repoint another
        // user's telephony part paths at the current user, leaving already-correct rows alone.
        if (exec_fmt(db, "mms-remap",
                     "UPDATE part SET _data='/data/user_de/%lld/'||"
                     "substr(_data,instr(_data,'com.android.providers.telephony/')) "
                     "WHERE _data LIKE '/data/user_de/%%/com.android.providers.telephony/%%' "
                     "AND _data NOT LIKE '/data/user_de/%lld/%%';", uid, uid) != 0) {
            sqlite3_close(db);
            return 6;
        }
        printf("%d\n", sqlite3_changes(db));
        sqlite3_close(db);
        return 0;
    }

    /* calllog-ended-after <calllog.db> <ms> (NWP-20261206-21): print how many call-log rows end strictly after <ms>.
     * An owner's call is left to native Telecom, so its only record is the call-log row Telecom writes; one that
     * ends after the #de push read the call log and before the switch to the gate is in no seal. roamd counts
     * those rows on a COPY of calllog.db and its -wal for the sign-out seal's evidence line (counts only).
     *
     * `date` is when the call was created, in ms, and `duration` its connected time in seconds (CallLog.Calls), so
     * date plus duration seconds is never later than the real end: the count can miss a call that ended just after
     * <ms>, never invent one. A NULL duration counts as 0.
     *
     * <ms> is ASCII digits and nothing else; strtoll alone would take a sign or leading space. It is bound, never
     * formatted into the statement. Read-only like accounts-count: -1 and exit 6 when the statement cannot be
     * prepared, bound or stepped (no `calls`, no date/duration column, a corrupt db), with the error on stderr
     * ending in a newline (accounts-count says why). */
    if (strcmp(op, "calllog-ended-after") == 0) {
        if (argc != 4) goto usage;
        const char *p = argv[3];
        if (!*p) goto usage;
        for (; *p; p++)
            if (!isdigit((unsigned char)*p)) goto usage;
        long long ms;
        if (parse_ll(argv[3], &ms) != 0) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM calls WHERE date + COALESCE(duration, 0) * 1000 > ?1;", -1,
                               &st, NULL) != SQLITE_OK ||
            sqlite3_bind_int64(st, 1, ms) != SQLITE_OK || sqlite3_step(st) != SQLITE_ROW) {
            fprintf(stderr, "calllog-ended-after: %s\n", sqlite3_errmsg(db));
            printf("-1\n"); /* calllog-ended-after */
            sqlite3_finalize(st);
            sqlite3_close(db);
            return 6;
        }
        printf("%lld\n", sqlite3_column_int64(st, 0));
        sqlite3_finalize(st);
        sqlite3_close(db);
        return 0;
    }

    /* calllog-rows <calllog.db> (NWP-20261217-04; docs/multi-device-convergence.md section 5.3): the call-log rows'
     * identity fields (number, date, duration, type, taken as stored, section 6.3) and their read state (new,
     * is_read), for convergence slice 3's base table. The format is the header's; CV3b's roamd helper reads it.
     * Read-only: one fixed SELECT, nothing from the caller but the path. It prints call data only to its caller's
     * pipe; the caller must never log it. Run on a COPY of calllog.db and its -wal, never on the live file.
     *
     * The statement is prepared before anything is printed, so a missing table or column prints nothing on stdout.
     * `end <n>` follows only SQLITE_DONE: a step error after some rows leaves no `end`, and the reader treats the
     * output as unread. Either error is one stderr line naming the op, ending in a newline. */
    if (strcmp(op, "calllog-rows") == 0) {
        if (argc != 3) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(db, "SELECT number, date, duration, type, new, is_read FROM calls ORDER BY _id;", -1,
                               &st, NULL) != SQLITE_OK) {
            fprintf(stderr, "calllog-rows: %s\n", sqlite3_errmsg(db)); /* calllog-rows prepare */
            sqlite3_finalize(st);
            sqlite3_close(db);
            return 6;
        }
        unsigned long long rows = 0;
        int rc;
        while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
            put_hex_field(st, 0);
            for (int c = 1; c < 6; c++) {
                fputc('\t', stdout);
                put_int_field(st, c);
            }
            fputc('\n', stdout);
            rows++;
        }
        if (rc != SQLITE_DONE) {
            fprintf(stderr, "calllog-rows: %s\n", sqlite3_errmsg(db));
            sqlite3_finalize(st);
            sqlite3_close(db);
            return 6;
        }
        printf("end %llu\n", rows);
        sqlite3_finalize(st);
        sqlite3_close(db);
        return 0;
    }

    /* sms-rows <mmssms.db> (NWP-20261224-01; docs/multi-device-convergence.md section 5.3): the SMS and MMS rows'
     * identity fields (section 6.3) and their read state (read, seen, locked), with an MMS's addr rows, its text
     * parts and a media part count, for convergence slice 4's base table. The format is the header's; CV4d's roamd
     * helper pipes it and CV4b's agent parses it.
     * Read-only: the db is opened SQLITE_OPEN_READONLY, five fixed SELECTs, nothing from the caller but the path. It
     * prints message data only to its caller's pipe; the caller must never log it. stderr carries `sms-rows: ` and
     * SQLite's own error text, never the path or a field. Run on a COPY of mmssms.db and its -wal, never on the live
     * file.
     *
     * Every statement is prepared before anything is printed, so a missing table or column prints nothing on
     * stdout. A pdu's addr rows and text parts are read whole before its line is printed. `end <n>` follows only
     * SQLITE_DONE of every step: a step error after some rows leaves no `end`, and the reader treats the output as
     * unread. Either error is one stderr line naming the op, ending in a newline, and exit 6. */
    if (strcmp(op, "sms-rows") == 0) {
        if (argc != 3) goto usage;
        if (sqlite3_open_v2(argv[2], &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
            fprintf(stderr, "sms-rows: %s\n", db ? sqlite3_errmsg(db) : "cannot open the database"); /* sms-rows open */
            sqlite3_close(db);
            return 3;
        }
        sqlite3_exec(db, "PRAGMA busy_timeout=4000;", NULL, NULL, NULL);
        static const char *const sql[5] = {
            "SELECT type, address, date, date_sent, body, read, seen, locked FROM sms ORDER BY _id;",
            "SELECT _id, m_id, msg_box, date, date_sent, read, seen, locked FROM pdu ORDER BY _id;",
            "SELECT type, address FROM addr WHERE msg_id = ?1;",
            "SELECT text FROM part WHERE mid = ?1 AND ct = 'text/plain' ORDER BY seq, _id;",
            "SELECT COUNT(*) FROM part WHERE mid = ?1 AND (ct IS NULL OR ct NOT IN ('text/plain', 'application/smil'));",
        };
        sqlite3_stmt *st[5] = {NULL, NULL, NULL, NULL, NULL};
        char err[512] = "";
        int ret = 0;
        for (int i = 0; i < 5; i++)
            if (sqlite3_prepare_v2(db, sql[i], -1, &st[i], NULL) != SQLITE_OK) {
                snprintf(err, sizeof(err), "%s", sqlite3_errmsg(db)); /* sms-rows prepare */
                ret = 6;
                break;
            }
        sqlite3_stmt *s = st[0], *p = st[1], *ad = st[2], *tx = st[3], *md = st[4];
        struct toks addrs = {NULL, 0, 0}, texts = {NULL, 0, 0};
        unsigned long long rows = 0;
        int rc = SQLITE_DONE;
        if (ret == 0) {
            while ((rc = sqlite3_step(s)) == SQLITE_ROW) {
                fputs("s\t", stdout);
                put_int_field(s, 0);
                fputc('\t', stdout);
                put_hex_field(s, 1); /* sms address */
                for (int c = 2; c < 4; c++) {
                    fputc('\t', stdout);
                    put_int_field(s, c);
                }
                fputc('\t', stdout);
                put_hex_field(s, 4); /* sms body */
                for (int c = 5; c < 8; c++) {
                    fputc('\t', stdout);
                    put_int_field(s, c);
                }
                fputc('\n', stdout);
                rows++;
            }
            if (rc != SQLITE_DONE) {
                snprintf(err, sizeof(err), "%s", sqlite3_errmsg(db));
                ret = 6;
            }
        }
        if (ret == 0) {
            while ((rc = sqlite3_step(p)) == SQLITE_ROW) {
                long long media = 0;
                if (pdu_children(db, ad, tx, md, sqlite3_column_int64(p, 0), &addrs, &texts, &media, err,
                                 sizeof(err)) != 0) {
                    ret = 6;
                    break;
                }
                fputs("m\t", stdout);
                put_hex_field(p, 1); /* pdu m_id */
                for (int c = 2; c < 8; c++) {
                    fputc('\t', stdout);
                    put_int_field(p, c);
                }
                fputc('\t', stdout);
                toks_put(&addrs);
                fputc('\t', stdout);
                toks_put(&texts);
                printf("\t%lld\n", media);
                rows++;
            }
            if (ret == 0 && rc != SQLITE_DONE) {
                snprintf(err, sizeof(err), "%s", sqlite3_errmsg(db));
                ret = 6;
            }
        }
        if (ret != 0) {
            fflush(stdout);
            fprintf(stderr, "sms-rows: %s\n", err); /* sms-rows error */
        } else {
            printf("end %llu\n", rows); /* sms-rows end */
        }
        toks_clear(&addrs);
        toks_clear(&texts);
        free(addrs.v);
        free(texts.v);
        for (int i = 0; i < 5; i++) sqlite3_finalize(st[i]);
        sqlite3_close(db);
        return ret;
    }

    /* contacts-rows <contacts2.db> (NWP-20261224-05; docs/multi-device-convergence.md section 8): each LOCAL raw
     * contact's Nowhere id (section 8.1, C1: data1 of a data row of the private MIME type), its version, its deleted
     * flag and its size, for convergence slice 5's base table. Since NWP-20261227-03 each c line is followed by the
     * raw contact's d lines: the data rows two phones can compare (section 8.2), the private id row and every
     * group-membership row left out, a photo row's data14 (its photo file id) printed as NULL. The format is the
     * header's. Synced-account raw contacts (section 8.3) are counted and never printed. Read-only: fixed SELECTs,
     * nothing from the caller but the path. It prints contact data only to its caller's pipe; the caller must never
     * log it. Run on a COPY of contacts2.db and its -wal, never on the live file.
     *
     * All three statements are prepared before anything is printed, so a missing table or column prints nothing on
     * stdout, and the synced count is read before the first c line. They run in one read transaction, so they see
     * one snapshot. A raw contact's d lines are read to SQLITE_DONE and sorted by their bytes in C (cmp_bytes)
     * before its c line prints. `end` follows only SQLITE_DONE: a step error after some rows leaves no `end`. Each
     * error is one stderr line naming the op, ending in a newline. */
    if (strcmp(op, "contacts-rows") == 0) {
        if (argc != 3) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
#define NW_ID_MIME "'vnd.android.cursor.item/vnd.nowhere.id'"
#define NW_LOCAL "EXISTS (SELECT 1 FROM accounts a WHERE a._id = r.account_id AND a.account_type IS NULL)"
#define NW_IS_ID "d.mimetype_id IN (SELECT m._id FROM mimetypes m WHERE m.mimetype = " NW_ID_MIME ")"
        static const char *const local_sql =
            "SELECT (SELECT COUNT(*) FROM data d WHERE d.raw_contact_id = r._id AND " NW_IS_ID "), "
            "(SELECT d.data1 FROM data d WHERE d.raw_contact_id = r._id AND " NW_IS_ID " LIMIT 1), "
            "r.version, r.deleted, "
            "(SELECT COUNT(*) FROM data d WHERE d.raw_contact_id = r._id AND NOT " NW_IS_ID "), "
            "(SELECT COALESCE(SUM(COALESCE(length(CAST(m.mimetype AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data1 AS BLOB)), 0) + COALESCE(length(CAST(d.data2 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data3 AS BLOB)), 0) + COALESCE(length(CAST(d.data4 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data5 AS BLOB)), 0) + COALESCE(length(CAST(d.data6 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data7 AS BLOB)), 0) + COALESCE(length(CAST(d.data8 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data9 AS BLOB)), 0) + COALESCE(length(CAST(d.data10 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data11 AS BLOB)), 0) + COALESCE(length(CAST(d.data12 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data13 AS BLOB)), 0) + COALESCE(length(CAST(d.data14 AS BLOB)), 0)"
            " + COALESCE(length(CAST(d.data15 AS BLOB)), 0)), 0)"
            " FROM data d LEFT JOIN mimetypes m ON m._id = d.mimetype_id"
            " WHERE d.raw_contact_id = r._id AND NOT " NW_IS_ID "), r._id "
            "FROM raw_contacts r WHERE " NW_LOCAL " ORDER BY r._id;";
        static const char *const synced_sql = "SELECT COUNT(*) FROM raw_contacts r WHERE NOT " NW_LOCAL ";";
        /* One raw contact's comparable data rows (NWP-20261227-03): the mimetype STRING (mimetype_id is local to the
         * provider) and data1..data15, never _id, raw_contact_id, data_version, is_primary or another local column. A
         * group-membership row is left out (its data1 is a groups row id); a photo row's data14 (its photo file id)
         * reads NULL. */
        static const char *const data_sql =
            "SELECT m.mimetype, d.data1, d.data2, d.data3, d.data4, d.data5, d.data6, d.data7, d.data8, d.data9, "
            "d.data10, d.data11, d.data12, d.data13, "
            "CASE WHEN m.mimetype = 'vnd.android.cursor.item/photo' THEN NULL ELSE d.data14 END, d.data15 "
            "FROM data d LEFT JOIN mimetypes m ON m._id = d.mimetype_id "
            "WHERE d.raw_contact_id = ?1 AND NOT " NW_IS_ID " "
            "AND m.mimetype IS NOT 'vnd.android.cursor.item/group_membership';";
#undef NW_ID_MIME
#undef NW_LOCAL
#undef NW_IS_ID
        sqlite3_stmt *st = NULL, *sy = NULL, *dt = NULL;
        struct slist dl = {0};
        unsigned long long rows = 0;
        long long synced = 0;
        int ret = 6, rc;
        if (sqlite3_exec(db, "BEGIN;", NULL, NULL, NULL) != SQLITE_OK ||
            sqlite3_prepare_v2(db, local_sql, -1, &st, NULL) != SQLITE_OK ||
            sqlite3_prepare_v2(db, synced_sql, -1, &sy, NULL) != SQLITE_OK ||
            sqlite3_prepare_v2(db, data_sql, -1, &dt, NULL) != SQLITE_OK) {
            fprintf(stderr, "contacts-rows: %s\n", sqlite3_errmsg(db)); /* contacts-rows prepare */
            goto ct_done;
        }
        rc = sqlite3_step(sy);
        if (rc == SQLITE_ROW) {
            synced = sqlite3_column_int64(sy, 0);
            rc = sqlite3_step(sy);
        }
        if (rc != SQLITE_DONE) {
            fprintf(stderr, "contacts-rows: %s\n", sqlite3_errmsg(db));
            goto ct_done;
        }
        while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
            slist_clear(&dl);
            if (sqlite3_reset(dt) != SQLITE_OK || sqlite3_bind_int64(dt, 1, sqlite3_column_int64(st, 6)) != SQLITE_OK) {
                fprintf(stderr, "contacts-rows: %s\n", sqlite3_errmsg(db));
                goto ct_done;
            }
            while ((rc = sqlite3_step(dt)) == SQLITE_ROW) {
                struct sbuf e = {0};
                sb_put(&e, "d", 1);
                for (int c = 0; c < 16; c++) {
                    sb_put(&e, "\t", 1);
                    sb_hex(&e, dt, c);
                }
                if (e.bad || !e.p || slist_push(&dl, e.p) != 0) {
                    free(e.p);
                    fprintf(stderr, "contacts-rows: out of memory\n");
                    goto ct_done;
                }
            }
            if (rc != SQLITE_DONE) {
                fprintf(stderr, "contacts-rows: %s\n", sqlite3_errmsg(db));
                goto ct_done;
            }
            if (dl.n > 1) qsort(dl.v, dl.n, sizeof(*dl.v), cmp_bytes); /* contacts-rows d lines by bytes */
            fputs("c\t", stdout);
            long long ids = sqlite3_column_int64(st, 0);
            if (ids == 1)
                put_hex_field(st, 1);
            else
                fputs(ids == 0 ? "-" : "+", stdout); /* no id row, or more than one */
            for (int c = 2; c < 6; c++) {
                fputc('\t', stdout);
                put_int_field(st, c);
            }
            fputc('\n', stdout);
            for (size_t i = 0; i < dl.n; i++) printf("%s\n", dl.v[i]);
            rows++;
        }
        if (rc != SQLITE_DONE) {
            fprintf(stderr, "contacts-rows: %s\n", sqlite3_errmsg(db));
            goto ct_done;
        }
        printf("end %llu %lld\n", rows, synced);
        ret = 0;
    ct_done:
        slist_clear(&dl);
        free(dl.v);
        sqlite3_finalize(st);
        sqlite3_finalize(sy);
        sqlite3_finalize(dt);
        if (ret == 0) sqlite3_exec(db, "COMMIT;", NULL, NULL, NULL);
        sqlite3_close(db);
        return ret;
    }

    /* calendar-rows <calendar.db> (NWP-20261224-06; docs/multi-device-convergence.md section 8): every event of a
     * LOCAL calendar with its UID_2445 and the columns, reminders and attendees its base digest covers (section 8.2),
     * for convergence slice 5's base table. Events of every other calendar are synced-account rows (section 8.3):
     * counted, never printed. The format is the header's. Read-only: fixed SELECTs, nothing from the caller but the
     * path. It prints calendar data only to its caller's pipe; the caller must never log it. Run on a COPY of
     * calendar.db and its -wal, never on the live file.
     *
     * All four statements are prepared before anything is printed, so a missing table or column prints nothing on
     * stdout. `end` follows only when every statement finished: a step error after some events leaves no `end`, and
     * the reader treats the output as unread. Each error is one stderr line naming the op, ending in a newline.
     * `COLLATE BINARY` keeps `LOCAL` exact even if a schema declares the column NOCASE; the synced count is every
     * event the local predicate does not hold for, an event with no Calendars row or a NULL account_type included. */
    if (strcmp(op, "calendar-rows") == 0) {
        if (argc != 3) goto usage;
        if (open_db(argv[2], &db) != 0) return 3;
#define CAL_LOCAL "c.account_type = 'LOCAL' COLLATE BINARY"
        /* The kind of each printed event column, 1..17: h by the hex rule, i by the integer rule. */
        static const char cal_kind[] = "-hihhhiihhhihhhhii";
        sqlite3_stmt *ev = NULL, *rem = NULL, *att = NULL, *syn = NULL;
        struct slist rl = {0}, al = {0};
        struct sbuf rs = {0}, as = {0};
        unsigned long long rows = 0;
        int ret = 6, rc;
        if (sqlite3_prepare_v2(db,
                               "SELECT e._id, e.uid2445, e.deleted, e.title, e.eventLocation, e.description, "
                               "e.dtstart, e.dtend, e.duration, e.eventTimezone, e.eventEndTimezone, e.allDay, "
                               "e.rrule, e.rdate, e.exrule, e.exdate, e.availability, e.accessLevel FROM Events e "
                               "JOIN Calendars c ON c._id = e.calendar_id WHERE " CAL_LOCAL " ORDER BY e._id;",
                               -1, &ev, NULL) != SQLITE_OK ||
            sqlite3_prepare_v2(db, "SELECT minutes, method FROM Reminders WHERE event_id = ?1;", -1, &rem, NULL) !=
                SQLITE_OK ||
            sqlite3_prepare_v2(db,
                               "SELECT attendeeEmail, attendeeName, attendeeRelationship, attendeeType, attendeeStatus "
                               "FROM Attendees WHERE event_id = ?1;",
                               -1, &att, NULL) != SQLITE_OK ||
            sqlite3_prepare_v2(db,
                               "SELECT COUNT(*) FROM Events e LEFT JOIN Calendars c ON c._id = e.calendar_id WHERE "
                               "NOT coalesce(" CAL_LOCAL ", 0);",
                               -1, &syn, NULL) != SQLITE_OK) {
            fprintf(stderr, "calendar-rows: %s\n", sqlite3_errmsg(db)); /* calendar-rows prepare */
            goto cal_done;
        }
#undef CAL_LOCAL
        while ((rc = sqlite3_step(ev)) == SQLITE_ROW) {
            sqlite3_int64 id = sqlite3_column_int64(ev, 0);
            if (cal_list(db, rem, id, 2, 0, &rl) != 0 || cal_list(db, att, id, 5, 2, &al) != 0) goto cal_done;
            if (rl.n > 1) qsort(rl.v, rl.n, sizeof(*rl.v), cmp_bytes); /* reminders by bytes */
            if (al.n > 1) qsort(al.v, al.n, sizeof(*al.v), cmp_bytes); /* attendees by bytes */
            if (cal_join(&rl, &rs) != 0 || cal_join(&al, &as) != 0) {
                fprintf(stderr, "calendar-rows: out of memory\n");
                goto cal_done;
            }
            fputc('e', stdout);
            for (int c = 1; c <= 17; c++) {
                fputc('\t', stdout);
                if (cal_kind[c] == 'i')
                    put_int_field(ev, c);
                else
                    put_hex_field(ev, c);
            }
            printf("\t%s\t%s\n", rs.p, as.p);
            rows++;
        }
        if (rc != SQLITE_DONE) {
            fprintf(stderr, "calendar-rows: %s\n", sqlite3_errmsg(db)); /* calendar-rows events step */
            goto cal_done;
        }
        if (sqlite3_step(syn) != SQLITE_ROW) {
            fprintf(stderr, "calendar-rows: %s\n", sqlite3_errmsg(db));
            goto cal_done;
        }
        printf("end %llu %lld\n", rows, (long long)sqlite3_column_int64(syn, 0));
        ret = 0;
    cal_done:
        slist_clear(&rl);
        slist_clear(&al);
        free(rl.v);
        free(al.v);
        free(rs.p);
        free(as.p);
        sqlite3_finalize(ev);
        sqlite3_finalize(rem);
        sqlite3_finalize(att);
        sqlite3_finalize(syn);
        sqlite3_close(db);
        return ret;
    }

    if (strcmp(op, "telscrub") == 0) {
        if (argc < 4) goto usage;
        for (int i = 3; i < argc; i++)
            if (!ident_ok(argv[i])) {
                fprintf(stderr, "nowhere_db_fix: bad table name %s\n", argv[i]);
                return 2;
            }
        if (open_db(argv[2], &db) != 0) return 3;
        // Per-table, failures skipped: a legacy schema without attachments/drm must not abort the batch
        // before VACUUM -- same rule the gate's old per-invocation CLI loop enforced. The FTS `words`
        // virtual table is deletable and purges its own shadow tables; VACUUM then collapses the pages.
        int cleared = 0;
        for (int i = 3; i < argc; i++)
            if (exec_fmt(db, argv[i], "DELETE FROM \"%s\";", argv[i]) == 0) cleared++;
        if (exec_fmt(db, "VACUUM", "VACUUM;") != 0) {
            sqlite3_close(db);
            return 6; // the scrub is the DELETEs, but an unvacuumed db still holds the bytes -- say so
        }
        // In WAL mode VACUUM's rewrite lands in the -wal file and the db file keeps the old pages (the deleted
        // bytes) until a checkpoint copies the new ones over them. Nothing else guarantees that: the provider
        // holds its own connection, so ours is not the last one and its close checkpoints nothing. TRUNCATE
        // also empties the -wal. In rollback-journal mode this is a no-op that reports success. A busy
        // checkpoint (a live reader pinning the log) means the old bytes may still be there -- say so.
        int wal_log = 0, wal_done = 0;
        if (sqlite3_wal_checkpoint_v2(db, NULL, SQLITE_CHECKPOINT_TRUNCATE, &wal_log, &wal_done) != SQLITE_OK) {
            fprintf(stderr, "nowhere_db_fix: wal_checkpoint(TRUNCATE): %s\n", sqlite3_errmsg(db));
            sqlite3_close(db);
            return 6;
        }
        printf("%d\n", cleared);
        sqlite3_close(db);
        return 0;
    }

usage:
    fprintf(stderr,
            "usage: nowhere_db_fix launcher-relabel <launcher.db> <serial>\n"
            "       nowhere_db_fix launcher-widgets <launcher.db>\n"
            "       nowhere_db_fix mms-remap <mmssms.db> <uid>\n"
            "       nowhere_db_fix telscrub <db> <table>...\n"
            "       nowhere_db_fix accounts-count <accounts_ce.db>\n"
            "       nowhere_db_fix accounts-google <accounts_ce.db>\n"
            "       nowhere_db_fix calllog-ended-after <calllog.db> <ms>\n"
            "       nowhere_db_fix calllog-rows <calllog.db>\n"
            "       nowhere_db_fix sms-rows <mmssms.db>\n"
            "       nowhere_db_fix contacts-rows <contacts2.db>\n"
            "       nowhere_db_fix calendar-rows <calendar.db>\n");
    return 2;
}
