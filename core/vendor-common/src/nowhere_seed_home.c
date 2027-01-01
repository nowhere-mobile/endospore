// nowhere_seed_home -- seed a FRESH roamed profile's launcher page 2.
//
// WHY THIS EXISTS AT ALL. Launcher3's default-layout importer takes only the DOCK (hotseat) from
// default_workspace and silently drops multi-screen DESKTOP items, so the second page has to be written
// into launcher.db after the launcher has created it. roamd used to do that by shelling out to
// /system/bin/sqlite3 -- which is a USERDEBUG-ONLY binary. On a `user` build it is absent, all three
// queries returned empty, and seeding silently never happened: page 2 was missing on every release device
// while working perfectly on lynx, the one device we build userdebug. (Found 2026-08-10.)
//
// WHY A PURPOSE-BUILT TOOL RATHER THAN SHIPPING THE SQLITE SHELL. A general SQL shell in a hardened
// release image is a capability we do not want present, whatever the file mode says. This binary does one
// job, takes no SQL from its caller, and is SELinux-labelled so only endospore_priv may exec it.
//
// Usage:  nowhere_seed_home <launcher.db> <default-home>                       (the page-2 seed)
//         nowhere_seed_home save-shortcuts <launcher.db> <owners> <out>          (NWP-20261217-08)
//         nowhere_seed_home put-shortcuts <launcher.db> <P> <rows>               (NWP-20261217-08)
//         nowhere_seed_home save-apps <launcher.db> <out>                        (NWP-20270107-09)
//
// Any other argument count, five arguments whose first is neither shortcut mode word, or four whose first is not
// `save-apps` (the program's own name included in each count), is usage (exit 2). An image whose tool predates the two
// shortcut modes answers exit 2 to both, which roamd reads as `nomode` and then does nothing more; one that predates
// save-apps answers exit 2 to it too. A call with three arguments, and save-apps with more, get a fixed usage line that
// names no path; the other usage errors print the program's name as it was called.
//
// Exit codes are DISTINCT so roamd can log a truthful reason -- the old shell path reported a missing
// sqlite3 as "no serial from launcher.db", which blamed the launcher for a build-configuration problem on
// a device whose logs cannot be read.
//
//   0  seeded (count on stdout), or nothing to do (workspace already populated)
//   2  bad usage
//   3  cannot open launcher.db
//   4  cannot read the default-home descriptor
//   5  no profile serial in launcher.db (the launcher has not imported its dock yet)
//   6  a database error while writing
//
// THE TWO SHORTCUT MODES (NWP-20261217-08). docs/product-decisions.md, 2026-11-22: "a pinned shortcut whose app comes
// back later in the session returns by saving its home-screen row at sign-in (option (a)), not by a framework patch".
// Launcher3 deletes the launcher.db row (favorites, itemType=6) of a pinned deep shortcut whose app is not installed
// when the session lands, so roamd saves those rows first and puts them back when the app is installed later.
//
// save-shortcuts <launcher.db> <owners> <out>: <owners> holds one package per line; a line that is not a package name
// ([A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+) is ignored and counted as `badowner`. At most MAX_OWNERS (4096) valid
// lines; one more is exit 4. Every favorites row with itemType=6 whose intent's `;package=<P>;` token names a listed
// owner (the whole token value, never a substring) is written to <out> when its container is -100 (desktop) or -101
// (hotseat), as a v1 line. One in a folder (container > 0, the folder's row id) is written as a v2 line when that
// container is a folder row (itemType=2) that itself sits on the desktop or the hotseat (NWP-20261230-23); a row whose
// folder is missing, is not itemType=2, or is not on -100/-101 is not written and is counted as `nofolder`. <out> is
// written whole, through <out>.tmp (0600) and a rename, so a failed save leaves the previous <out> in place.
//   stdout `saved <n> infolder <f> badowner <b> nofolder <k>`, where <f> counts the v2 lines (included in <n>); exit 0,
//   2 usage, 3 cannot open the db, 4 cannot read <owners> or write <out>, 6 a db error.
// save ISSUES NO WRITE STATEMENT: SELECTs only. It still opens READ-WRITE (never CREATE): a READ-ONLY connection
// cannot checkpoint, so on a WAL-mode launcher.db it leaves a launcher.db-wal and -shm behind (host-measured, SQLite
// 3.50.4), and roamd's root process creates them with a label Launcher3 cannot use. A read-write connection removes
// them when it closes.
//
// The <out> line, TAB-separated, one per row, ordered by _id:
//   <P> v1 <container> <screen> <cellX> <cellY> <spanX> <spanY> <rank> <hex title> <hex intent>
//   <P> v2 <folder id> <screen> <cellX> <cellY> <spanX> <spanY> <rank> <hex title> <hex intent>
//          <folder container> <folder screen> <folder cellX> <folder cellY>                      (one line, 15 fields)
// A desktop or hotseat row is always v1, byte for byte as before; a v2 line carries its folder's own placement so the
// row can still come home when the folder is gone. An older tool reads a v2 line as malformed.
// Both texts are lower-case hex of their UTF-8 bytes, so a TAB or a newline in a title cannot split a line; an empty
// title is an empty field.
//
// put-shortcuts <launcher.db> <P> <rows>: in ONE transaction (BEGIN IMMEDIATE), inserts each line of <rows> whose
// first field is P as an itemType=6 row with profileId = the serial the page-2 seed reads (the first container=-101
// row) and restored=0. Lines of other owners are ignored and not counted. Not inserted, and counted: `dup` (an
// itemType=6 row with the same intent exists), `occupied` (hotseat: a -101 row on the same screen; desktop: a -100 row
// on the same screen whose cell rectangle overlaps; a hotseat or folder row never occupies a desktop cell),
// `malformed` (a NUL byte in any field, a field count other than 11 for v1 or 15 for v2, another version, bad hex, a
// number out of range, a v1 container or a v2 folder container other than -100/-101, or an intent whose `;package=`
// token is not P). Screen, cellX, cellY and rank (the folder's too) are 0..2147483647, a v2 folder id 1..2147483647,
// spanX and spanY 1..1000.
// A v2 line, after the dup check: when the row with _id = <folder id> is still a folder (itemType=2) it is inserted
// with container = <folder id> and its saved screen, cell, span and rank; a row in that folder already holding that
// rank moves it to max(rank in the folder)+1, never `occupied`; when that max is already 2147483647 it
// takes the lowest rank >= 0 no row in that folder holds. When the folder is gone it is inserted on the
// folder's saved cell (<folder container>, screen, cellX, cellY, span 1x1, rank 0) through the same `occupied` check
// a v1 row of that container takes. A folder that sat on the hotseat puts it on that hotseat slot; no free cell is
// searched for and no folder is re-created.
// The checks run inside the transaction, so they see rows inserted earlier in it. Nothing to insert rolls back; any
// insert error rolls back everything and exits 6.
//   stdout `put <n> dup <d> occupied <o> malformed <m>`; exit 0, 2 usage, 3 cannot open the db, 4 cannot read
//   <rows>, 5 no -101 row (no serial), 6 a db error.
//
// THE APP-ICON COUNT (NWP-20270107-09). docs/product-decisions.md, 2026-12-23: "a missing app-icon home row counts as
// dropped only across a sign-in, and is counted, not put back". save-apps lists how many home-screen icons each app has,
// so that a later slice can compare the list of one session's last save with the next session's first. NOTHING CALLS
// IT YET. It gives a count per package, not a row's identity, because an icon moved to another cell or folder is still
// there.
//
// save-apps <launcher.db> <out>: every favorites row with itemType=0 whose container is -100 (desktop) or -101
// (hotseat), or a folder row (itemType=2) that itself sits on -100 or -101. A row whose folder is missing, is not
// itemType=2 or sits elsewhere is counted as `nofolder` and not listed; a row in any other container is ignored. The
// package is the part before the first '/' of the intent's first `;component=` value, or, only when there is no such
// token, its first `;package=` value; a value ends at the next ';'. An intent with neither token, a value no ';' closes,
// a component with no '/' and a name that is not a package name (as in <owners> above) are counted as `badrow` and not
// listed.
// <out> holds one line per package, `<package><TAB><rows>`, sorted by bytes, each package once; at most MAX_OWNERS
// packages, one more is exit 4. No row to list gives an empty <out> and exit 0. <out> is written whole, through
// <out>.tmp (0600, exclusive) and a rename after the db is closed, so any failure leaves the previous <out> in place.
//   stdout `apps <rows> packages <p> nofolder <k> badrow <b>`, where <rows> is the rows listed; exit 0, 2 usage,
//   3 cannot open the db, 4 cannot write <out> or too many packages, 6 a db error.
// Like save-shortcuts it ISSUES NO WRITE STATEMENT and opens READ-WRITE (never CREATE), for the same WAL reason.
//
// No mode prints a package, a title, an intent, a row or folder id, a path or an SQLite message, on stdout or
// stderr: counts and fixed words only.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sqlite3.h>

#define MAX_LINE 1024

// The launcher's own containers: -100 is the desktop (what we seed), -101 the hotseat (what the launcher
// imported for us, and where we read the profile serial from).
#define CONTAINER_DESKTOP (-100)
#define CONTAINER_HOTSEAT (-101)

static int scalar(sqlite3 *db, const char *sql, long long *out) {
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) != SQLITE_OK) return -1;
    int rc = sqlite3_step(st);
    int found = 0;
    if (rc == SQLITE_ROW) { *out = sqlite3_column_int64(st, 0); found = 1; }
    sqlite3_finalize(st);
    return found ? 0 : -1;
}

static int save_shortcuts(const char *dbp, const char *ownersp, const char *outp);
static int put_shortcuts(const char *dbp, const char *pkg, const char *rowsp);
static int save_apps(const char *dbp, const char *outp);

int main(int argc, char **argv) {
    if (argc == 4 && strcmp(argv[1], "save-apps") == 0) return save_apps(argv[2], argv[3]);
    // Every other call with three arguments, and save-apps with more: fixed text, because argv[0] may be a path.
    if (argc == 4 || (argc > 4 && strcmp(argv[1], "save-apps") == 0)) {
        fprintf(stderr, "usage: nowhere_seed_home save-apps <launcher.db> <out>\n");
        return 2;
    }
    if (argc == 5 && strcmp(argv[1], "save-shortcuts") == 0) return save_shortcuts(argv[2], argv[3], argv[4]);
    if (argc == 5 && strcmp(argv[1], "put-shortcuts") == 0) return put_shortcuts(argv[2], argv[3], argv[4]);
    if (argc != 3) {
        fprintf(stderr, "usage: %s <launcher.db> <default-home>\n", argv[0]);
        return 2;
    }
    const char *dbpath = argv[1], *descpath = argv[2];

    sqlite3 *db = NULL;
    if (sqlite3_open_v2(dbpath, &db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        fprintf(stderr, "seed-home: cannot open %s: %s\n", dbpath, db ? sqlite3_errmsg(db) : "?");
        if (db) sqlite3_close(db);
        return 3;
    }

    // ONLY seed a genuinely empty workspace. A profile that already has desktop items is either not fresh
    // or has been arranged by its owner, and stamping defaults over that would be worse than doing nothing.
    long long ndesk = 0;
    if (scalar(db, "SELECT COUNT(*) FROM favorites WHERE container=-100;", &ndesk) != 0) {
        fprintf(stderr, "seed-home: cannot count workspace items\n");
        sqlite3_close(db);
        return 6;
    }
    if (ndesk != 0) {
        printf("skip: workspace already has %lld item(s)\n", ndesk);
        sqlite3_close(db);
        return 0;
    }

    // The serial comes from the launcher's OWN hotseat rows: it is exactly the profileId this user's items
    // carry, and reading it here avoids `dumpsys user`, which the enforcing endospore_priv domain cannot
    // pipe-read (system_server -> endospore_priv fifo write is AVC-denied).
    long long serial = 0;
    if (scalar(db, "SELECT profileId FROM favorites WHERE container=-101 LIMIT 1;", &serial) != 0) {
        fprintf(stderr, "seed-home: no profile serial (launcher has not imported its dock yet)\n");
        sqlite3_close(db);
        return 5;
    }

    FILE *f = fopen(descpath, "r");
    if (!f) {
        fprintf(stderr, "seed-home: cannot read %s\n", descpath);
        sqlite3_close(db);
        return 4;
    }

    // One transaction: a half-seeded page is worse than an unseeded one, because the empty-workspace guard
    // above would then refuse to try again.
    if (sqlite3_exec(db, "BEGIN", NULL, NULL, NULL) != SQLITE_OK) {
        fclose(f); sqlite3_close(db);
        return 6;
    }

    const char *ins =
        "INSERT INTO favorites (title,intent,container,screen,cellX,cellY,spanX,spanY,itemType,profileId,restored)"
        " VALUES ('',?,?,?,?,?,1,1,0,?,0);";
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, ins, -1, &st, NULL) != SQLITE_OK) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        fclose(f); sqlite3_close(db);
        return 6;
    }

    char line[MAX_LINE];
    int rows = 0, bad = 0;
    while (fgets(line, sizeof line, f)) {
        char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\0' || *p == '\n' || *p == '\r' || *p == '#') continue;   // blank / comment

        // screen|cellX|cellY|pkg|cls -- tokenized one past that, so a sixth field is SEEN and the line refused
        // rather than cut off silently.
        char *fields[6]; int n = 0;
        for (char *tok = p; n < 6; ) {
            fields[n++] = tok;
            char *bar = strchr(tok, '|');
            if (!bar) break;
            *bar = '\0';
            tok = bar + 1;
        }
        if (n != 5) { bad++; continue; }
        for (char *e = fields[4] + strlen(fields[4]); e > fields[4] && (e[-1] == '\n' || e[-1] == '\r'); ) *--e = '\0';
        if (!*fields[3] || !*fields[4]) { bad++; continue; }

        // strtol("") consumes nothing and leaves `end` on the NUL, so an EMPTY numeric field must be refused
        // before the parse or "||1|pkg|cls" would land on screen 0.
        if (!*fields[0] || !*fields[1] || !*fields[2]) { bad++; continue; }
        char *end = NULL;
        long screen = strtol(fields[0], &end, 10); if (!end || *end) { bad++; continue; }
        long cx     = strtol(fields[1], &end, 10); if (!end || *end) { bad++; continue; }
        long cy     = strtol(fields[2], &end, 10); if (!end || *end) { bad++; continue; }
        if (screen < 0 || cx < 0 || cy < 0) { bad++; continue; }

        char intent[MAX_LINE * 2];
        snprintf(intent, sizeof intent,
                 "#Intent;action=android.intent.action.MAIN;category=android.intent.category.LAUNCHER;"
                 "launchFlags=0x10200000;component=%s/%s;end", fields[3], fields[4]);

        sqlite3_reset(st);
        sqlite3_bind_text(st, 1, intent, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(st, 2, CONTAINER_DESKTOP);
        sqlite3_bind_int64(st, 3, screen);
        sqlite3_bind_int64(st, 4, cx);
        sqlite3_bind_int64(st, 5, cy);
        sqlite3_bind_int64(st, 6, serial);
        if (sqlite3_step(st) != SQLITE_DONE) {
            fprintf(stderr, "seed-home: insert failed: %s\n", sqlite3_errmsg(db));
            sqlite3_finalize(st);
            sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
            fclose(f); sqlite3_close(db);
            return 6;
        }
        rows++;
    }
    sqlite3_finalize(st);
    fclose(f);

    if (rows == 0) {
        // Nothing usable in the descriptor: roll back rather than commit an empty transaction, and say so.
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        fprintf(stderr, "seed-home: descriptor yielded no rows (%d malformed)\n", bad);
        sqlite3_close(db);
        return 0;
    }
    if (sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK) {
        fprintf(stderr, "seed-home: commit failed: %s\n", sqlite3_errmsg(db));
        sqlite3_close(db);
        return 6;
    }
    printf("seeded %d\n", rows);
    if (bad) fprintf(stderr, "seed-home: %d malformed line(s) skipped\n", bad);
    sqlite3_close(db);
    return 0;
}

// ---- the shortcut modes (NWP-20261217-08; the header says what and why) -------------------------------------------

#define MAX_OWNERS 4096
#define MAX_OWNER_LEN 255
#define MAX_ROW_LINE (1024 * 1024)
#define MAX_COORD 2147483647LL
#define MAX_SPAN 1000LL

// [A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+ over exactly n bytes.
static int is_package(const char *s, size_t n) {
    if (n == 0 || n > MAX_OWNER_LEN) return 0;
    if (!((s[0] >= 'A' && s[0] <= 'Z') || (s[0] >= 'a' && s[0] <= 'z'))) return 0;
    int dots = 0;
    size_t seg = 1;   // bytes in the current segment
    for (size_t i = 1; i < n; i++) {
        char c = s[i];
        if (c == '.') {
            if (seg == 0) return 0;
            dots++; seg = 0;
        } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') {
            seg++;
        } else {
            return 0;
        }
    }
    return dots > 0 && seg > 0;
}

// The value of the intent's FIRST `;package=` token, up to the next ';'. Intent.toUri() escapes a ';' inside a value,
// so the first such token is the intent's own package. Returns 0 when there is none or it is not closed by ';'.
static int intent_package(const char *in, size_t n, const char **pkg, size_t *plen) {
    static const char tok[] = ";package=";
    const size_t tl = sizeof tok - 1;
    for (size_t i = 0; i + tl <= n; i++) {
        if (memcmp(in + i, tok, tl) != 0) continue;
        size_t s = i + tl, e = s;
        while (e < n && in[e] != ';') e++;
        if (e >= n) return 0;
        *pkg = in + s; *plen = e - s;
        return 1;
    }
    return 0;
}

static int hex_put(FILE *o, const unsigned char *b, size_t n) {
    static const char dig[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        if (fputc(dig[b[i] >> 4], o) == EOF || fputc(dig[b[i] & 15], o) == EOF) return -1;
    }
    return 0;
}

static int save_fail(sqlite3 *db, FILE *o, const char *tmp, int rc) {
    if (o) fclose(o);
    if (tmp) unlink(tmp);
    if (db) sqlite3_close(db);
    return rc;
}

static int save_shortcuts(const char *dbp, const char *ownersp, const char *outp) {
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        fprintf(stderr, "save-shortcuts: cannot open launcher.db\n");
        if (db) sqlite3_close(db);
        return 3;
    }

    // The owners, in a bounded table: one more valid line than MAX_OWNERS is exit 4, never a silent cut.
    static char owners[MAX_OWNERS][MAX_OWNER_LEN + 1];
    static size_t olen[MAX_OWNERS];
    int nowners = 0, badowner = 0;
    FILE *of = fopen(ownersp, "r");
    if (!of) {
        fprintf(stderr, "save-shortcuts: cannot read the owners\n");
        return save_fail(db, NULL, NULL, 4);
    }
    char *line = NULL; size_t cap = 0; ssize_t got;
    while ((got = getline(&line, &cap, of)) != -1) {
        size_t n = (size_t)got;
        if (n && line[n - 1] == '\n') n--;
        if (!is_package(line, n)) { badowner++; continue; }
        if (nowners == MAX_OWNERS) {
            fprintf(stderr, "save-shortcuts: more than %d owners\n", MAX_OWNERS);
            free(line); fclose(of);
            return save_fail(db, NULL, NULL, 4);
        }
        memcpy(owners[nowners], line, n); owners[nowners][n] = '\0'; olen[nowners] = n;
        nowners++;
    }
    int rerr = ferror(of);
    free(line); fclose(of);
    if (rerr) {
        fprintf(stderr, "save-shortcuts: cannot read the owners\n");
        return save_fail(db, NULL, NULL, 4);
    }

    // <out>.tmp: a stale one (a crash mid-save) is removed, then the file is created exclusively, so a link planted
    // at that path is never followed.
    size_t ol = strlen(outp);
    char *tmp = malloc(ol + 5);
    if (!tmp) return save_fail(db, NULL, NULL, 4);
    memcpy(tmp, outp, ol); memcpy(tmp + ol, ".tmp", 5);
    unlink(tmp);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    FILE *o = fd >= 0 ? fdopen(fd, "w") : NULL;
    if (!o) {
        if (fd >= 0) { close(fd); unlink(tmp); }
        free(tmp);
        fprintf(stderr, "save-shortcuts: cannot write the output\n");
        return save_fail(db, NULL, NULL, 4);
    }

    const char *sel = "SELECT container,screen,cellX,cellY,spanX,spanY,rank,title,intent FROM favorites"
                      " WHERE itemType=6 ORDER BY _id;";
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, sel, -1, &st, NULL) != SQLITE_OK) {
        fprintf(stderr, "save-shortcuts: cannot read the favorites\n");
        int r = save_fail(db, o, tmp, 6); free(tmp); return r;
    }
    // The folder a row with container > 0 sits in (NWP-20261230-23): its own row, and only a folder (itemType=2).
    const char *fsel = "SELECT container,screen,cellX,cellY FROM favorites WHERE _id=?1 AND itemType=2;";
    sqlite3_stmt *fst = NULL;
    if (sqlite3_prepare_v2(db, fsel, -1, &fst, NULL) != SQLITE_OK) {
        sqlite3_finalize(st);
        fprintf(stderr, "save-shortcuts: cannot read the favorites\n");
        int r = save_fail(db, o, tmp, 6); free(tmp); return r;
    }
    int saved = 0, infolder = 0, nofolder = 0, werr = 0, rc;
    while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
        const unsigned char *intent = sqlite3_column_text(st, 8);
        size_t ilen = (size_t)sqlite3_column_bytes(st, 8);
        const char *pkg; size_t plen;
        if (!intent || !intent_package((const char *)intent, ilen, &pkg, &plen)) continue;
        int listed = 0;
        for (int i = 0; i < nowners && !listed; i++)
            if (olen[i] == plen && memcmp(owners[i], pkg, plen) == 0) listed = 1;
        if (!listed) continue;
        long long container = sqlite3_column_int64(st, 0);
        long long fpos[4] = {0, 0, 0, 0};   // the folder's container, screen, cellX, cellY
        int v2 = 0;
        if (container > 0) {
            sqlite3_bind_int64(fst, 1, container);
            int frc = sqlite3_step(fst);
            if (frc == SQLITE_ROW) for (int i = 0; i < 4; i++) fpos[i] = sqlite3_column_int64(fst, i);
            sqlite3_reset(fst);
            if (frc != SQLITE_ROW && frc != SQLITE_DONE) { rc = frc; break; }
            if (frc != SQLITE_ROW || (fpos[0] != CONTAINER_DESKTOP && fpos[0] != CONTAINER_HOTSEAT)) {
                nofolder++; continue;
            }
            v2 = 1;
        } else if (container != CONTAINER_DESKTOP && container != CONTAINER_HOTSEAT) {
            continue;
        }
        const unsigned char *title = sqlite3_column_text(st, 7);
        size_t tlen = title ? (size_t)sqlite3_column_bytes(st, 7) : 0;
        if (fprintf(o, "%.*s\t%s\t%lld\t%lld\t%lld\t%lld\t%lld\t%lld\t%lld\t", (int)plen, pkg, v2 ? "v2" : "v1",
                    container, sqlite3_column_int64(st, 1), sqlite3_column_int64(st, 2), sqlite3_column_int64(st, 3),
                    sqlite3_column_int64(st, 4), sqlite3_column_int64(st, 5), sqlite3_column_int64(st, 6)) < 0) werr = 1;
        if (hex_put(o, title, tlen) != 0) werr = 1;
        if (fputc('\t', o) == EOF) werr = 1;
        if (hex_put(o, intent, ilen) != 0) werr = 1;
        if (v2 && fprintf(o, "\t%lld\t%lld\t%lld\t%lld", fpos[0], fpos[1], fpos[2], fpos[3]) < 0) werr = 1;
        if (fputc('\n', o) == EOF) werr = 1;
        saved++;
        if (v2) infolder++;
    }
    sqlite3_finalize(st);
    sqlite3_finalize(fst);
    if (rc != SQLITE_DONE) {
        fprintf(stderr, "save-shortcuts: cannot read the favorites\n");
        int r = save_fail(db, o, tmp, 6); free(tmp); return r;
    }
    // Close the db BEFORE the rename: the read-write close is what removes a WAL db's -wal and -shm.
    if (sqlite3_close(db) != SQLITE_OK) {
        fprintf(stderr, "save-shortcuts: cannot close launcher.db\n");
        int r = save_fail(NULL, o, tmp, 6); free(tmp); return r;
    }
    if (fflush(o) != 0 || ferror(o)) werr = 1;
    if (fclose(o) != 0) werr = 1;
    if (werr || rename(tmp, outp) != 0) {
        fprintf(stderr, "save-shortcuts: cannot write the output\n");
        unlink(tmp); free(tmp);
        return 4;
    }
    free(tmp);
    printf("saved %d infolder %d badowner %d nofolder %d\n", saved, infolder, badowner, nofolder);
    return 0;
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

// Lower-case hex of n chars into out (n/2 bytes). 0 on success.
static int hex_decode(const char *s, size_t n, unsigned char *out) {
    if (n % 2) return -1;
    for (size_t i = 0; i < n; i += 2) {
        int h = hex_val(s[i]), l = hex_val(s[i + 1]);
        if (h < 0 || l < 0) return -1;
        out[i / 2] = (unsigned char)(h << 4 | l);
    }
    return 0;
}

// A decimal in [lo, hi]: digits only (a leading '-' allowed), no empty field, no trailing text, no overflow.
static int parse_num(const char *s, long long lo, long long hi, long long *v) {
    if (!*s) return -1;
    const char *p = s + (*s == '-');
    if (!*p) return -1;
    for (const char *q = p; *q; q++) if (*q < '0' || *q > '9') return -1;
    errno = 0;
    char *end = NULL;
    long long x = strtoll(s, &end, 10);
    if (errno || !end || *end || x < lo || x > hi) return -1;
    *v = x;
    return 0;
}

static int has_row(sqlite3_stmt *st, int *err) {
    int rc = sqlite3_step(st);
    sqlite3_reset(st);
    if (rc == SQLITE_ROW) return 1;
    if (rc != SQLITE_DONE) *err = 1;
    return 0;
}

static int put_fail(sqlite3 *db, sqlite3_stmt **sts, int nst, FILE *f, char *line, int rc) {
    for (int i = 0; i < nst; i++) if (sts[i]) sqlite3_finalize(sts[i]);
    sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    if (f) fclose(f);
    free(line);
    sqlite3_close(db);
    return rc;
}

static int put_shortcuts(const char *dbp, const char *pkg, const char *rowsp) {
    size_t pl = strlen(pkg);
    if (!is_package(pkg, pl)) {
        fprintf(stderr, "put-shortcuts: the owner is not a package name\n");
        return 2;
    }
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        fprintf(stderr, "put-shortcuts: cannot open launcher.db\n");
        if (db) sqlite3_close(db);
        return 3;
    }
    FILE *f = fopen(rowsp, "r");
    if (!f) {
        fprintf(stderr, "put-shortcuts: cannot read the rows\n");
        sqlite3_close(db);
        return 4;
    }
    // IMMEDIATE: the write lock is taken before the checks, so no other writer can fill a cell between a check and
    // the insert it allows.
    if (sqlite3_exec(db, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK) {
        fprintf(stderr, "put-shortcuts: cannot begin\n");
        fclose(f); sqlite3_close(db);
        return 6;
    }

    enum { S_SERIAL, S_DUP, S_HOT, S_DESK, S_INS, S_FOLDER, S_RANK, S_MAXRANK, S_FREERANK, S_N };
    static const char *const sql[S_N] = {
        "SELECT profileId FROM favorites WHERE container=-101 LIMIT 1;",
        "SELECT 1 FROM favorites WHERE itemType=6 AND intent=?1 LIMIT 1;",
        "SELECT 1 FROM favorites WHERE container=-101 AND screen=?1 LIMIT 1;",
        "SELECT 1 FROM favorites WHERE container=-100 AND screen=?1"
        " AND cellX < ?2 + ?4 AND ?2 < cellX + coalesce(spanX,1)"
        " AND cellY < ?3 + ?5 AND ?3 < cellY + coalesce(spanY,1) LIMIT 1;",
        "INSERT INTO favorites (title,intent,container,screen,cellX,cellY,spanX,spanY,rank,itemType,profileId,restored)"
        " VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,6,?10,0);",
        "SELECT 1 FROM favorites WHERE _id=?1 AND itemType=2 LIMIT 1;",
        "SELECT 1 FROM favorites WHERE container=?1 AND rank=?2 LIMIT 1;",
        "SELECT coalesce(max(rank),0) FROM favorites WHERE container=?1;",
        "SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM favorites WHERE container=?1 AND rank=0) THEN 0"
        " ELSE (SELECT min(f.rank)+1 FROM favorites f WHERE f.container=?1 AND f.rank>=0 AND f.rank<2147483647"
        " AND NOT EXISTS (SELECT 1 FROM favorites g WHERE g.container=?1 AND g.rank=f.rank+1)) END;",
    };
    sqlite3_stmt *sts[S_N] = {0};
    char *line = NULL;
    for (int i = 0; i < S_N; i++) {
        if (sqlite3_prepare_v2(db, sql[i], -1, &sts[i], NULL) != SQLITE_OK) {
            fprintf(stderr, "put-shortcuts: cannot prepare\n");
            return put_fail(db, sts, S_N, f, line, 6);
        }
    }

    // The serial, as the page-2 seed reads it. No -101 row is exit 5; a failed query is exit 6.
    long long serial = 0;
    int rc = sqlite3_step(sts[S_SERIAL]);
    if (rc == SQLITE_DONE) {
        fprintf(stderr, "put-shortcuts: no profile serial (launcher has not imported its dock yet)\n");
        return put_fail(db, sts, S_N, f, line, 5);
    }
    if (rc != SQLITE_ROW) {
        fprintf(stderr, "put-shortcuts: cannot read the serial\n");
        return put_fail(db, sts, S_N, f, line, 6);
    }
    serial = sqlite3_column_int64(sts[S_SERIAL], 0);
    sqlite3_reset(sts[S_SERIAL]);

    int nput = 0, dup = 0, occ = 0, malformed = 0, dberr = 0;
    size_t cap = 0; ssize_t got;
    unsigned char *title = NULL, *intent = NULL;
    while ((got = getline(&line, &cap, f)) != -1) {
        size_t n = (size_t)got;
        if (n && line[n - 1] == '\n') line[--n] = '\0';
        // Split on TAB, keeping empty fields; one past fifteen (v2) so a sixteenth is SEEN.
        // Each field's length is its BYTE length (to the next TAB or the line end), never strlen: an embedded NUL
        // would otherwise hide the bytes after it from the version, number and hex checks.
        char *fld[16]; size_t fl[16]; int nf = 0;
        char *s = line;
        for (;;) {
            if (nf == 16) break;
            char *t = memchr(s, '\t', (size_t)(line + n - s));
            fld[nf] = s;
            fl[nf++] = (size_t)((t ? t : line + n) - s);
            if (!t) break;
            *t = '\0'; s = t + 1;
        }
        if (fl[0] != pl || memcmp(fld[0], pkg, pl) != 0) continue;   // another owner's line (pkg holds no NUL)
        int hasnul = 0;
        for (int i = 0; i < nf && !hasnul; i++) if (memchr(fld[i], '\0', fl[i])) hasnul = 1;
        if (hasnul || n > MAX_ROW_LINE) { malformed++; continue; }
        int v2;
        if (nf == 11 && strcmp(fld[1], "v1") == 0) v2 = 0;
        else if (nf == 15 && strcmp(fld[1], "v2") == 0) v2 = 1;
        else { malformed++; continue; }
        // v[0] is the container (v1) or the folder's row id (v2); fv is a v2 line's folder placement.
        long long v[7], fv[4];
        static const long long lo[7] = {-101, 0, 0, 0, 1, 1, 0};
        static const long long hi[7] = {-100, MAX_COORD, MAX_COORD, MAX_COORD, MAX_SPAN, MAX_SPAN, MAX_COORD};
        static const long long flo[4] = {-101, 0, 0, 0};
        static const long long fhi[4] = {-100, MAX_COORD, MAX_COORD, MAX_COORD};
        int bad = 0;
        for (int i = 0; i < 7 && !bad; i++)
            if (parse_num(fld[2 + i], (v2 && i == 0) ? 1 : lo[i], (v2 && i == 0) ? MAX_COORD : hi[i], &v[i]) != 0) bad = 1;
        for (int i = 0; v2 && i < 4 && !bad; i++) if (parse_num(fld[11 + i], flo[i], fhi[i], &fv[i]) != 0) bad = 1;
        if (bad) { malformed++; continue; }
        size_t thl = fl[9], ihl = fl[10];
        free(title); free(intent);
        title = malloc(thl / 2 + 1); intent = malloc(ihl / 2 + 1);
        if (!title || !intent) { dberr = 1; break; }
        if (ihl == 0 || hex_decode(fld[9], thl, title) != 0 || hex_decode(fld[10], ihl, intent) != 0) {
            malformed++; continue;
        }
        const char *ip; size_t ipl;
        if (!intent_package((const char *)intent, ihl / 2, &ip, &ipl) || ipl != pl || memcmp(ip, pkg, pl) != 0) {
            malformed++; continue;
        }

        sqlite3_bind_text(sts[S_DUP], 1, (const char *)intent, (int)(ihl / 2), SQLITE_TRANSIENT);
        int isdup = has_row(sts[S_DUP], &dberr);
        if (dberr) break;
        if (isdup) { dup++; continue; }

        // A v2 line: into its folder when that folder row still exists, a same-rank row there moving it to the end;
        // else onto the folder's own saved cell (1x1, rank 0), through the same occupied check a v1 row takes.
        int infold = 0;
        if (v2) {
            sqlite3_bind_int64(sts[S_FOLDER], 1, v[0]);
            int exists = has_row(sts[S_FOLDER], &dberr);
            if (dberr) break;
            if (exists) {
                infold = 1;
                sqlite3_bind_int64(sts[S_RANK], 1, v[0]);
                sqlite3_bind_int64(sts[S_RANK], 2, v[6]);
                int samerank = has_row(sts[S_RANK], &dberr);
                if (dberr) break;
                if (samerank) {
                    sqlite3_bind_int64(sts[S_MAXRANK], 1, v[0]);
                    rc = sqlite3_step(sts[S_MAXRANK]);
                    long long mx = rc == SQLITE_ROW ? sqlite3_column_int64(sts[S_MAXRANK], 0) : 0;
                    sqlite3_reset(sts[S_MAXRANK]);
                    if (rc != SQLITE_ROW) { dberr = 1; break; }
                    if (mx < MAX_COORD) {
                        v[6] = mx + 1;
                    } else {
                        // max+1 is past Launcher3's int rank: the lowest rank >= 0 no row in the folder holds instead,
                        // so the new row never shares a rank. A folder holding every rank 0..MAX_COORD cannot exist;
                        // a NULL answer is still counted `occupied`, never a collision.
                        sqlite3_bind_int64(sts[S_FREERANK], 1, v[0]);
                        rc = sqlite3_step(sts[S_FREERANK]);
                        int isnull = rc == SQLITE_ROW && sqlite3_column_type(sts[S_FREERANK], 0) == SQLITE_NULL;
                        long long fr = rc == SQLITE_ROW ? sqlite3_column_int64(sts[S_FREERANK], 0) : 0;
                        sqlite3_reset(sts[S_FREERANK]);
                        if (rc != SQLITE_ROW) { dberr = 1; break; }
                        if (isnull || fr < 0 || fr > MAX_COORD) { occ++; continue; }
                        v[6] = fr;
                    }
                }
            } else {
                v[0] = fv[0]; v[1] = fv[1]; v[2] = fv[2]; v[3] = fv[3];
                v[4] = 1; v[5] = 1; v[6] = 0;
            }
        }

        int taken = 0;
        if (infold) {
            // inside a folder: no cell is occupied, the rank above orders it
        } else if (v[0] == CONTAINER_HOTSEAT) {
            sqlite3_bind_int64(sts[S_HOT], 1, v[1]);
            taken = has_row(sts[S_HOT], &dberr);
        } else {
            for (int i = 0; i < 5; i++) sqlite3_bind_int64(sts[S_DESK], i + 1, v[1 + i]);
            taken = has_row(sts[S_DESK], &dberr);
        }
        if (dberr) break;
        if (taken) { occ++; continue; }

        sqlite3_stmt *ins = sts[S_INS];
        sqlite3_bind_text(ins, 1, (const char *)title, (int)(thl / 2), SQLITE_TRANSIENT);
        sqlite3_bind_text(ins, 2, (const char *)intent, (int)(ihl / 2), SQLITE_TRANSIENT);
        for (int i = 0; i < 7; i++) sqlite3_bind_int64(ins, 3 + i, v[i]);
        sqlite3_bind_int64(ins, 10, serial);
        rc = sqlite3_step(ins);
        sqlite3_reset(ins);
        if (rc != SQLITE_DONE) { dberr = 1; break; }
        nput++;
    }
    free(title); free(intent);
    if (dberr) {
        fprintf(stderr, "put-shortcuts: a database error, nothing inserted\n");
        return put_fail(db, sts, S_N, f, line, 6);
    }
    if (ferror(f)) {
        fprintf(stderr, "put-shortcuts: cannot read the rows, nothing inserted\n");
        return put_fail(db, sts, S_N, f, line, 4);
    }
    for (int i = 0; i < S_N; i++) sqlite3_finalize(sts[i]);
    fclose(f); free(line);
    if (nput == 0) {
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    } else if (sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK) {
        fprintf(stderr, "put-shortcuts: commit failed, nothing inserted\n");
        sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
        sqlite3_close(db);
        return 6;
    }
    sqlite3_close(db);
    printf("put %d dup %d occupied %d malformed %d\n", nput, dup, occ, malformed);
    return 0;
}

// ---- the app-icon count (NWP-20270107-09; the header says what and why) -------------------------------------------

struct app_count { char name[MAX_OWNER_LEN + 1]; int icons; };

static int app_cmp(const void *a, const void *b) {
    return strcmp(((const struct app_count *)a)->name, ((const struct app_count *)b)->name);
}

// The value of the FIRST `tok` in the intent, up to the next ';': 1 found, 0 no such token, -1 no ';' closes it.
static int first_value(const char *in, size_t n, const char *tok, const char **val, size_t *vlen) {
    size_t tl = strlen(tok), at = 0;
    while (at + tl <= n && memcmp(in + at, tok, tl) != 0) at++;
    if (at + tl > n) return 0;
    *val = in + at + tl;
    const char *end = memchr(*val, ';', (size_t)(in + n - *val));
    if (!end) return -1;
    *vlen = (size_t)(end - *val);
    return 1;
}

// The app an icon's intent starts. A component that is there but unusable is refused, never replaced by the package
// token: that token may name another app.
static int icon_package(const char *in, size_t n, const char **pkg, size_t *plen) {
    int got = first_value(in, n, ";component=", pkg, plen);
    if (got > 0) {
        const char *slash = memchr(*pkg, '/', *plen);
        if (!slash) return 0;
        *plen = (size_t)(slash - *pkg);
    } else if (got == 0) {
        got = first_value(in, n, ";package=", pkg, plen);
    }
    return got > 0 && is_package(*pkg, *plen);
}

// <out> through <out>.tmp, as save_shortcuts writes it: a stale .tmp is removed, then the file is created exclusively.
static int write_apps(const char *outp, const struct app_count *apps, int napps) {
    size_t ol = strlen(outp);
    char *tmp = malloc(ol + 5);
    if (!tmp) return -1;
    memcpy(tmp, outp, ol); memcpy(tmp + ol, ".tmp", 5);
    unlink(tmp);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) { free(tmp); return -1; }
    FILE *o = fdopen(fd, "w");
    int werr = !o;
    if (!o) close(fd);
    for (int i = 0; i < napps && !werr; i++)
        if (fprintf(o, "%s\t%d\n", apps[i].name, apps[i].icons) < 0) werr = 1;
    if (o && ferror(o)) werr = 1;
    if (o && fclose(o) != 0) werr = 1;
    if (!werr && rename(tmp, outp) != 0) werr = 1;
    if (werr) unlink(tmp);
    free(tmp);
    return werr ? -1 : 0;
}

static int save_apps(const char *dbp, const char *outp) {
    sqlite3 *db = NULL;
    // READ-WRITE for the WAL reason in the header; every statement below is a SELECT.
    int rc = sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READWRITE, NULL);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "save-apps: cannot open launcher.db\n");
        return save_fail(db, NULL, NULL, 3);
    }
    sqlite3_stmt *icons = NULL, *home = NULL;
    if (sqlite3_prepare_v2(db, "SELECT container,intent FROM favorites WHERE itemType=0;", -1, &icons, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(db, "SELECT 1 FROM favorites WHERE _id=?1 AND itemType=2 AND container IN (-100,-101);", -1,
                           &home, NULL) != SQLITE_OK) {
        sqlite3_finalize(icons);
        fprintf(stderr, "save-apps: cannot read the favorites\n");
        return save_fail(db, NULL, NULL, 6);
    }

    static struct app_count apps[MAX_OWNERS];
    int napps = 0, listed = 0, nofolder = 0, badrow = 0, full = 0;
    while (!full && (rc = sqlite3_step(icons)) == SQLITE_ROW) {
        long long where = sqlite3_column_int64(icons, 0);
        if (where > 0) {
            int dberr = 0;
            sqlite3_bind_int64(home, 1, where);
            int athome = has_row(home, &dberr);
            if (dberr) { rc = SQLITE_ERROR; break; }
            if (!athome) { nofolder++; continue; }
        } else if (where != CONTAINER_DESKTOP && where != CONTAINER_HOTSEAT) {
            continue;
        }
        const char *intent = (const char *)sqlite3_column_text(icons, 1);
        const char *pkg; size_t plen;
        if (!intent || !icon_package(intent, (size_t)sqlite3_column_bytes(icons, 1), &pkg, &plen)) {
            badrow++; continue;
        }
        int at = 0;
        while (at < napps && (memcmp(apps[at].name, pkg, plen) != 0 || apps[at].name[plen] != '\0')) at++;
        if (at == napps) {
            if (napps == MAX_OWNERS) { full = 1; continue; }
            memcpy(apps[at].name, pkg, plen);   // static storage: the rest is already NUL
            napps++;
        }
        apps[at].icons++;
        listed++;
    }
    sqlite3_finalize(icons);
    sqlite3_finalize(home);
    if (full) {
        fprintf(stderr, "save-apps: more than %d packages\n", MAX_OWNERS);
        return save_fail(db, NULL, NULL, 4);
    }
    if (rc != SQLITE_DONE) {
        fprintf(stderr, "save-apps: cannot read the favorites\n");
        return save_fail(db, NULL, NULL, 6);
    }
    // Closed BEFORE <out> is written: the read-write close is what removes a WAL db's -wal and -shm.
    if (sqlite3_close(db) != SQLITE_OK) {
        fprintf(stderr, "save-apps: cannot close launcher.db\n");
        return 6;
    }
    qsort(apps, (size_t)napps, sizeof apps[0], app_cmp);
    if (write_apps(outp, apps, napps) != 0) {
        fprintf(stderr, "save-apps: cannot write the output\n");
        return 4;
    }
    printf("apps %d packages %d nofolder %d badrow %d\n", listed, napps, nofolder, badrow);
    return 0;
}
