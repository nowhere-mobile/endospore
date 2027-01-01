# The Release Desk (stages 4 to 6)

Design: `docs/release-desk.md` §4, §5.4, §5.5, §7 stages 4 and 5, and §9 (stage 6). Work IDs
`NWP-20261202-24` (stage 4) and `NWP-20261205-04` (stage 5). The private socket is stage 5, part 1
(`NWP-20261205-06`).

The Release Desk is a page on the build host. The operator reaches it over the tailnet through `tailscale serve`.
The Desk does these things:

- It lists the releases that the maintainer opened, with the state of each release.
- It runs `sign-release.sh --preflight-only` and shows one line for each check, green, amber or red.
- It signs the device images through `sign-release.sh` (stage 5, below).
- It runs `verify-release.sh` and shows pass or fail for each device. After a verify in which every device
  passes, it writes the release's SBOM (below).
- It gives each waiting installer manifest to the Manifest Signer.
- It receives each signature and places it only after its own three checks (§5.4).
- It runs the four public checks of runbook §7 for each device and compares the edge's bytes with its own (below).
- It opens a release for the maintainer ([Open a release](#open-a-release-the-maintainer)).
- It builds each device on the build host ([Build the devices](#build-the-devices-stage-6-95-slice-4)).
- It publishes the OTA to the canary and then to the fleet
  ([Publish the OTA: the canary](#publish-the-ota-the-canary-nwp-20261224-15), [The fleet](#the-fleet-nwp-20261225-23)).
- It records the canary's pass for the maintainer ([The canary passed](#the-canary-passed-the-maintainer)).
- It uploads the factory and webfactory zips to R2 before the installers
  ([Upload the images to R2](#upload-the-images-to-r2-nwp-20261227-20)).
- It publishes each device's installer ([Publish the installer](#publish-the-installer-nwp-20261225-24)).
- It publishes the source and the images ([Source and images](#source-and-images-nwp-20261219-03)).
- It opens the marker bump PR ([The marker bump PR](#the-marker-bump-pr-nwp-20261224-16)).

## Sign the device images (stage 5)

The release page shows one passphrase field and a Sign button only when both of these are true:

- The last preflight is ready.
- The Desk serves on its private Unix socket: `make_server` marks that server `private`. Over loopback TCP, the
  Desk shows no field and answers Sign with 403. The shipped socket unit is the private one, in use on the build host
  since 2026-11-17. Only the TCP fallback at the end of Install refuses Sign.

When the operator presses Sign, the Desk does these things:

1. It starts `setsid --ctty bash sign-release.sh <BN> <commit> <dev>[:<out>]...` as its own child. The child gets a
   pseudo-terminal as its controlling terminal, as tmux gives it today. Echo is off on that terminal. `setsid` is
   from util-linux and execs in place, so the script stays a child of the Desk (`sitting-guard.sh` allows ancestors).
2. It copies the script's output to `results/<BN>/sign.out` (mode 0600).
3. It writes the passphrase to the terminal once, after the script prints its prompt. If the script stops before
   the prompt, the Desk never writes the passphrase.
4. It shows each device as waiting, signing, signed or failed, and the session's result: signed, some failed,
   wrong passphrase, refused before the prompt, timed out, or ended without a result.

A failed device shows "Retry this device" with its own passphrase field. Retry runs the script for that device
alone. A Retry that meets a wrong passphrase, or a refusal before the prompt, leaves the device failed.

The passphrase rules:

- The Desk holds the passphrase only in memory, between the button press and the write to the terminal.
- The Desk never writes it to a file, a log line, a URL or a reply. It is never on the child's argv.
- The child's environment never holds `password` or `PW`. The Desk removes both.
- The Desk refuses an empty passphrase, a passphrase longer than 1024 bytes, and any control character (400). The
  script's own refusal of an empty passphrase stays.

A session holds the Desk's one child slot until the script ends, so preflight, verify and signatures answer 409
while it runs. A session that runs longer than 7200 seconds per device gets TERM on its process group. The script's
TERM trap removes the key dirs. The Desk does the same when it cannot go on, for example when `sign.out` cannot be
written. It keeps the child slot until the script exits, or until 60 seconds after TERM, when it sends KILL and waits.
A session is "signed" only when every device of the release is signed, so a Retry of one device does not hide another
failed device. If the Desk itself dies, the kernel sends HUP to the session, and the script's HUP
trap removes the key dirs.

## Verify writes the SBOM (stage 6, §9.5 slice 5)

Design: `docs/release-desk.md` §9.2 step 3 and §9.4 check 9. Work ID `NWP-20261217-30`.

After `verify-release.sh`, the Desk writes the release's SPDX SBOM only when every device of the release passes.
It holds the Desk's one child slot for this step too. The Desk does these checks first, and writes nothing when one
fails:

1. It reads each device's signed artifact, `releases/<BN>/release-<dev>-<BN>/<dev>-target_files.zip`. It takes
   `SYSTEM/etc/nowhere-ota-version` and `SYSTEM/etc/nowhere/source-commit` from it. A missing zip or entry gives
   "artifact unreadable".
2. All devices must carry the same version ("versions differ"). The version must be X.Y.Z, the rule of
   `ci/gen-sbom.py` ("version not X.Y.Z").
3. All devices must carry the same 40-hex source commit ("source commits differ").
4. The `ENDOSPORE_REPO` checkout must be at that source commit, and that commit must start with the release's
   commit ("checkout not at the source commit"). "The release checkout" below puts it there.
5. No tracked file of the checkout is modified: `git status --porcelain --untracked-files=no` is empty
   ("checkout modified").

The Desk then runs `python3 -I <repo>/ci/gen-sbom.py --repo <repo> --version <V> --build <BN> --created <UTC now>
-o <tree>/releases/<BN>/nowhere-phone-<V>-<BN>.spdx.json`. The version comes from the signed artifact. The Desk
keeps an existing SBOM file and never runs gen-sbom over it, because the file records its `created` time.

The release page shows one line under Verify: "SBOM written: <file>", "SBOM already written: <file>" or "SBOM not
written: <reason>". The reason is one of the fixed reasons above, or the first `gen-sbom: REFUSED` line. When
gen-sbom gives no REFUSED line, the reason is "gen-sbom ran past its time limit", "gen-sbom did not start" or
"gen-sbom wrote no file". Details
shows gen-sbom's standard error (`results/<BN>/sbom.stderr`). The page shows no line when a device did not pass.
`verify.json` holds the result as `sbom`, and `log.jsonl` gets one `sbom` line with the result only.

## Files

| File | What it is |
| --- | --- |
| `release_desk.py` | The Desk: `open` (the maintainer) and `serve` (systemd). Python 3, standard library only. |
| `nowhere-release-desk.socket` | The systemd user socket: `%t/nowhere-release-desk.sock` (`/run/user/<uid>/nowhere-release-desk.sock`), a Unix socket, mode 0600. |
| `nowhere-release-desk.service` | The systemd user service: `serve --idle 900`. It stops after 15 idle minutes. |
| `test_release_desk.py` | The suite. Run it plain and with `--mutate`. |

## Install (the signing user, on the build host)

Do these steps as the signing user. Lingering for this user is on since 2026-11-07, so systemd can start the Desk
when nobody is logged in.

1. Copy the Desk:
   `mkdir -p ~/nowhere-release-desk && cp release_desk.py ~/nowhere-release-desk/`
2. Copy the two units:
   `mkdir -p ~/.config/systemd/user && cp nowhere-release-desk.socket nowhere-release-desk.service ~/.config/systemd/user/`
3. Write the tailnet name into `~/.config/nowhere-release-desk.env`, one line:
   `NOWHERE_DESK_NAME=<the build host's tailnet name>`.
   The name stays out of the repo. Add `NOWHERE_AGENT=<path>` on a second line if the agent is not at
   `/tmp/agent_host`.
   Add `NOWHERE_OTA_STORE_CONF=<path to the store conf>` on another line: `sign-release.sh` reads the published
   OTA marker of every ring through it, and the Desk hands the script its own environment, so without it the
   preflight's `ota-conf` line is red (*"The build host has no store settings for the update check"*), as it
   was at the first real signing (0.5.59, 2026-11-19, `NWP-20261119-34`).
   The canary's OTA publish and its marker read source the same file (`docs/release-desk.md` §9.6 Q5).
   Add `NOWHERE_DESK_MAINTAINER=<the maintainer's Tailscale login>` on another line. The login stays out of the
   repo, like the name. "The maintainer" below says what it gates.
   Add `NOWHERE_DESK_INSTALLER_BASE=https://<the installer host>` on another line for the public checks (below).
   The value is exactly `https://` and a lowercase host: no path, no trailing slash, no port, no query and no user.
   If the line is missing or has any other form, the page says that it is not set and every public check answers
   409.
   For the marker bump PR (below), add three lines: `NOWHERE_DESK_GITEA_API=https://<the Gitea host>/api/v1`,
   `NOWHERE_DESK_GITEA_REPO=<owner>/nowhere-phone` and `NOWHERE_DESK_GITEA_TOKEN=<the bot account's token>`. The API
   base is `https://`, a lowercase host and an optional port, and it ends with `/api/v1`. The token is the bot's
   (`docs/release-desk.md` §9.3, option (b)): write to `nowhere-phone` only, and `main` protected so that it cannot
   merge. Without all three lines, the bump refuses.
   For the installer publish (below), add two lines: `NOWHERE_DESK_INSTALLER_SSH=root@<the beta storefront host>`
   and `NOWHERE_DESK_INSTALLER_KEY=<path of the publish-only private key>`. The host is lowercase letters, digits,
   dots and hyphens only. The key must be a file. The Desk puts the path on ssh's argv and never opens the file.
   Without both lines, the section "Publish the installer" says so and offers nothing. After editing the file, run
   `systemctl --user restart nowhere-release-desk.service`; an open release survives the restart.
4. Build the host agent (the phone's own signature check) from this checkout into the path `NOWHERE_AGENT` names:
   `(cd core/agent && CGO_ENABLED=0 GOOS=linux go build -o /tmp/agent_host .)`, with that path in place of
   `/tmp/agent_host` when `NOWHERE_AGENT` names another path.
   Rebuild it with the same command whenever `core/agent` changes. The Desk runs
   `editions/endospore/build/check-agent-fresh.sh` on the agent before every signature check and in every
   preflight. Until you rebuild it, the preflight shows a red `agent` line and every signature is refused
   `agent stale` (`agent freshness unknown` when the Desk cannot tell). Without the agent, the Desk refuses every
   signature with `agent missing`.
5. Start the socket:
   `systemctl --user daemon-reload && systemctl --user enable --now nowhere-release-desk.socket`.
   Then `systemctl --user status nowhere-release-desk.socket` shows
   `Listen: /run/user/<uid>/nowhere-release-desk.sock (Stream)`.
6. Make the Desk's release worktree, one time. Run this as the operator, on the build host:
   `git -C <main clone> worktree add --detach <path> origin/main`. The main clone is `/mnt/build/nowhere-phone`.
   Then add `ENDOSPORE_REPO=<path>` to `~/.config/nowhere-release-desk.env` and restart the Desk as in step 3.
   The Desk moves this worktree to each release's commit. It never moves the main clone, so other users of the
   main clone are not affected (`docs/release-desk.md` §9.3, option (b)). "The release checkout" below says more.

7. Make the publish-only key, one time (`docs/release-desk.md` §9.3 "A path to the storefront box", option (a)).
   As the signing user, run `ssh-keygen -t ed25519 -N '' -C nowhere-release-desk -f ~/.ssh/nowhere-installer`.
   Then run `chmod 0600 ~/.ssh/nowhere-installer`. The key is not passphrase-protected, because the Desk runs ssh
   with `BatchMode=yes`. Its forced command limits it to one act.
   Add the storefront's host key to `~/.ssh/known_hosts`: run `ssh-keyscan -t ed25519 <the beta storefront host>`,
   compare the fingerprint with the one Chester reads on the box (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`),
   and only then append the line. The Desk runs ssh with `StrictHostKeyChecking=yes`, so an unknown host key fails.
   Give Chester the public half, `~/.ssh/nowhere-installer.pub`. Chester installs it on the beta storefront box as
   nowhere-cloud `deploy/installer-deploy.md` §3c says, with its forced command, `from=` the build host's address and
   `restrict`. Then set the two lines of step 3 and restart the Desk.

**Chester's root step:**

1. Run `tailscale serve --help` and make sure that it lists a `unix:` target.
2. Run `tailscale serve --bg --https=443 unix:/run/user/<uid of the signing user>/nowhere-release-desk.sock`.

Tailscale then sends the caller's login in the `Tailscale-User-Login` header. To a `unix:` target it sends
`Host: localhost` and the tailnet name in `X-Forwarded-Host` (Tailscale 1.104.5, checked on the build host
2026-11-17). On the Unix socket the Desk accepts the tailnet name in `Host`, or `localhost` with the tailnet name in
`X-Forwarded-Host`; a TCP Desk never reads that header. It refuses anything else, and a request without a login, with
403. Open the Desk at `https://<the full tailnet name>/`: the short name has no certificate.

If `tailscale serve` has no `unix:` target, use the old TCP socket. In `nowhere-release-desk.socket`, replace the
two lines `ListenStream=%t/nowhere-release-desk.sock` and `SocketMode=0600` with `ListenStream=127.0.0.1:8770`.
Then run `tailscale serve --bg --https=443 http://127.0.0.1:8770`. That Desk refuses Sign and the push of "Source and
images" (403), because the Desk does not mark a TCP port private. Every other act stays open on it, the OTA publish
included, and any local user can connect to it (Known limits).

## The release checkout (stage 6, §9.5 slice 3)

Design: `docs/release-desk.md` §9.3 "The checkout" (option (b)) and §9.4 check 1. Work ID `NWP-20261224-14`.

The Checkout section of the release page comes before Preflight. Its button "Put the checkout at this release's
commit" sends `POST /api/release/<BN>/checkout`. The Desk takes its one child slot without waiting (409 "busy"),
then does these steps in order. When a step fails, the Desk refuses and does not do the steps after it:

1. The release record must name a full 40-hex commit. The Desk refuses a shorter one before any `git` command.
2. `ENDOSPORE_REPO` must be a linked worktree: `git rev-parse --git-dir` differs from `--git-common-dir`. The Desk
   refuses a main clone, because §9.3 rejected option (a).
3. No tracked file is modified: `git status --porcelain --untracked-files=no` is empty. A detached checkout
   would carry the edits to the new commit.
4. `git fetch -q origin`, then `git checkout -q --detach <commit>`.
5. `sh <repo>/editions/endospore/build/verified-commit-guard.sh <repo> <commit>` exits 0. The guard runs from the
   commit just checked out. On exit 1 or 2 the refusal is the guard's first line on standard error.

The Desk keeps untracked files, for example a canary-pass file. The guard allows them on purpose. But git
refuses step 4 while an untracked file has the path of a file in the commit. So once a bump PR that was opened by
hand has merged, remove that release's pass file from the checkout. A guard refusal can leave `HEAD` at the commit.
The earlier refusals move neither `HEAD` nor a tracked file.

`results/<BN>/checkout.json` holds the last result: `result` (`ok` or `refused`), `head`, `reason` (the guard's
line, or the refusal), `utc` and `login`. The page shows it under the button. `log.jsonl` gets one `checkout` line
with the result only. Preflight, sign, verify and the SBOM step read `ENDOSPORE_REPO` as before, which is now this
worktree. Slice 4 (Build) calls the same step before every build ("Build the devices" below).

## Build the devices (stage 6, §9.5 slice 4)

Design: `docs/release-desk.md` §9.2 step 2, §9.3 "Running a build", §9.4 checks 1 to 3 and §9.6 Q4. Work ID
`NWP-20261225-21`.

The Build section of the release page comes after Checkout and before Preflight. Its button "Build the devices"
sends `POST /api/release/<BN>/build`. The Desk queues every device of the release that is not built. A failed
device shows "Rebuild this device", which sends `POST /api/release/<BN>/build/<dev>` and queues that device again.
The Desk refuses both requests (409) and queues nothing in these cases:

- A device of this release is signed, or a signing session runs. A new build would orphan the signatures.
- A device of this release is already queued or building.
- "Rebuild this device" names a device that has not failed.

A POST only queues. A tick starts the build. The Desk ticks on each release-page request and on each pass of its
idle loop (every 5 seconds), so the queue moves when no page is open. One tick does one step under the child lock,
taken without waiting:

1. If a device is building, the Desk reads its unit with `systemctl --user show -p ActiveState --value <unit>`.
   While the unit runs, the Desk does nothing else. When the unit has ended, the Desk reads its output and marks the
   device built or failed.
2. If no device is building, the Desk takes the oldest queued device of all open releases. It puts the checkout at
   the release's commit ("The release checkout" above). If the checkout is refused, the device fails with the
   checkout's words. Then the Desk runs `systemctl --user reset-failed <unit>` and starts the unit:

       systemd-run --user --unit=nowhere-build-<BN>-<dev> --collect \
         -p StandardOutput=truncate:<state>/results/<BN>/build-<dev>.out \
         --working-directory=<repo> --setenv=VARIANT=user --setenv=OUT_DIR=<out> \
         --setenv=ENDOSPORE_REPO=<repo> [--setenv=ENDOSPORE_TREE=<tree>] \
         bash <repo>/editions/endospore/build/build-device.sh <dev> <BN>

   `<out>` is the out dir of the release record, or `out-<dev>`. The Desk passes `ENDOSPORE_TREE` only when its own
   environment sets it. The unit gets the user manager's environment, not the Desk's. The Desk never passes
   `--release`, a ring or a token. If `systemd-run` fails, the device fails with "the build did not start".

The build is not a child of the Desk. A Desk restart loses nothing: `results/<BN>/build.json` and the unit outlive it.
The Desk does not exit on idle while a device is queued or building.

A device is built only when its unit has ended and its output holds all of these lines:

    built build_number.txt = <BN>
    image os-ref           = os-<dev>  (want ...)
    image build number     = <BN>  (want ...)
    == [<time>] <dev> BUILD DONE (no --release).

The Desk compares each value with its own expectation, never with the "want" that the script prints. A `FAILED:`
line anywhere fails the device. The page shows each of the three lines green or red. A missing line is red.
Details shows the end of the output.

While any device of any release is queued or building, the Desk refuses Sign, Preflight, Verify and Checkout
(409, "A build is pending. Wait for it to finish."). `sitting-guard.sh` also refuses a signing sitting while a build
runs.

From a terminal on the build host, as the signing user:

    journalctl --user -u nowhere-build-<BN>-<dev>      # the unit's log
    systemctl --user stop nowhere-build-<BN>-<dev>     # stop a build; the next tick marks the device failed

Runbook §1's command stays valid in a shell (§9.6 Q11). The Desk does not see a build started that way.

## The maintainer

Design: `docs/release-desk.md` §9.3 and §9.6 Q2 (`NWP-20261217-27`). Three acts of the release are the
maintainer's alone (§9.2):

- Step 1, open a release: `POST /api/open`, the Open form on the Desk's first page (`NWP-20261224-13`).
- Step 6, record the canary pass: `POST /api/release/<BN>/canary-pass`.
- Step 11, open the marker bump PR: `POST /api/release/<BN>/bump` (`NWP-20261224-16`, "The marker bump PR" below).
  Its form asks the Desk for the next free work ID: `POST /api/release/<BN>/bump/suggest` (`NWP-20270107-05`). That
  route is the maintainer's alone too.

`NOWHERE_DESK_MAINTAINER` in the env file names the maintainer's Tailscale login (Install, step 3). The Desk compares
the caller's login with it exactly: a different case, a prefix or a longer login is a different login. The Desk
answers 403 `maintainer only` to every other login on these routes. It does this after the login, Host and
Origin checks and before it reads the body. It writes one `maintainer-only` line to `log.jsonl` for each refusal.
When `NOWHERE_DESK_MAINTAINER` is not set, the Desk answers 403 to every login, and `serve` writes one line about it
to standard error at start. The Desk shows the Open form only to the maintainer's login. Every other login, and
every login while `NOWHERE_DESK_MAINTAINER` is not set, sees the first page without the form. The canary-pass form is
described in [The canary passed](#the-canary-passed-the-maintainer) below. The `open` command in a shell stays valid
(§9.6 Q11).

## Open a release (the maintainer)

Design: `docs/release-desk.md` §9.4 Open and §9.6 Q1 (`NWP-20261224-13`). Read the verified commit where you did
the verifying, as `docs/release-runbook.md` §2 says. Do not read it from the build host's checkout.

The maintainer opens a release with the Open form on the Desk's first page:

1. Type the build number, the devices (for example `lynx tokay:out-tokay`) and the verified commit in full (40
   lowercase hex characters).
2. Click "Check". The Desk runs the checks below and shows the values back. It writes nothing yet.
3. Read the values. Click "Open this release". The Desk runs every check again, then opens the release and shows
   its page.

The Desk refuses, and opens nothing, when:

- The build number, the devices or the commit fail the checks of the `open` command below. The reply gives the
  same words.
- The commit is not 40 hex characters. The form does not take a short commit.
- The release is already open (409).
- Another check, verify, signing session or publication runs (409 `busy`).
- `git fetch origin` fails in `ENDOSPORE_REPO` ("fetch failed. Nothing was opened.").
- The commit is not an ancestor of `refs/remotes/origin/main` after that fetch ("This commit is not on origin/main
  after a fetch.").

The fetch is a check only. The Desk never reads a commit from the checkout's HEAD. The Desk keeps no state between
"Check" and "Open this release": the second request opens the values that it names, after the same checks. The
record is the record of the `open` command, with `opened_by` set to `desk:<login>`.

The Desk can open the release and then lose its answer to "Open this release". The page then says that the release
can be open now. Reload the page and look for the release in the list. If the release is open, "Check" gets 409
"already open" and the Desk changes nothing.

The shell command stays valid as the terminal path (§9.6 Q11). It runs as the signing user on the build host. End
that shell before Sign, or the sitting guard refuses it as a foreign process:

    python3 ~/nowhere-release-desk/release_desk.py open <BN> <verified-commit> lynx tokay:out-tokay

The arguments are the arguments of `sign-release.sh`. The Desk refuses a build number that is not 10 digits, a
device that is not lowercase letters and digits, a device named twice, and a commit that is not 7-40 hex. The shell
does not fetch and does not check `origin/main`.

## Sign the installer manifests (the operator)

The Manifest Signer can take the manifests from the Desk and send the signatures back (`NWC-20261217-02`; no release is
recorded as signed this way yet):

1. Type the Desk's name (it ends in `.ts.net`, without `https://`) in "Release Desk address" and click "Get the
   manifests from the Desk".
2. Check each row against the release, choose the encrypted key file, type its passphrase and click Sign.
3. Read the Desk's answer beside each signature.

Drag and drop still works, and is the fallback:

1. On the release page, click "Download for the Signer" for each waiting manifest.
2. Drop those `<dev>-manifest-<BN>.json` files on the Manifest Signer and sign them.
3. Drop the Signer's `<dev>-manifest-<BN>.json.sig` files on the release page.

Do not use `manifests-<BN>.tar` for this. The Desk records the hash of each manifest that it gives out. It refuses
a signature over a manifest that it did not give out.

The Desk places a signature only when all of these checks pass:

- The manifest on disk has the same sha256 as the manifest that the Desk gave out.
- The agent's `ota-release-check` accepts the signature, with the committed `ota-mandatory/<version>` file. This is
  the check that phones use.
- The manifest's `images[0].size` and `images[0].sha256` match the webfactory zip on disk.
- Just before the Desk writes the `.sig`, the manifest on disk is still byte for byte the manifest that the agent
  checked. A new handout during the check does not change this reference.

The Desk refuses a different signature when a `.sig` file is already there. It writes nothing for a refusal.

## Publish the OTA: the canary (`NWP-20261224-15`)

Design: `docs/release-desk.md` §9.2 step 5, §9.3 "The store conf, for steps 5 to 7", §9.4 rows "OTA publish" and
"OTA read-back", §9.5 slice 7 and §9.6 Q5 and Q8. The terminal path of `docs/release-runbook.md` §5 stays valid. The
section "Publish the OTA: the canary" follows Manifests.

The canary is the one release device that the `CANARY_DEVICES="..."` line of
`editions/endospore/build/canary-guard.sh` names (husky since 2026-12-07, `NWP-20261208-35`; ~~frankel since 2026-11-24~~). The Desk reads that line as text. It
never runs or sources the guard. If the line is missing, or the release holds no canary or two, the section says why
and offers nothing. The section shows "Publish the canary's OTA" only when all of these hold:

1. The canary passed the last Verify (`results/<BN>/verify.json`).
2. The canary's installer manifest has a placed `.sig` (step 4 comes before step 5).
3. `NOWHERE_OTA_STORE_CONF` names a file (Install, step 3). The Desk checks the path and never opens the file.
4. `<canary>-ota_update-<BN>.zip` is in the canary's release dir.
5. The canary's signed target-files zip holds an `N.N.N` version. The Desk publishes that version, never a typed one.
6. The canary has no "published" record.

The page runs no child and takes no lock. The button sends `POST /api/release/<BN>/ota/<dev>/publish`, with no body.
The Desk takes its one child slot (409 "busy" when another task runs) and checks the host agent's freshness
(`check-agent-fresh.sh`). A stale or unknown agent is refused and nothing runs. Then it runs exactly:

    bash <ENDOSPORE_REPO>/editions/endospore/build/e4-ota-publish.sh --device <canary> <zip> <version> \
         <NOWHERE_OTA_STORE_CONF> <NOWHERE_AGENT>

It adds no other flag, ever: no ring, `--force`, `--stable-current`, `--without-canary` or `--first-notes` (§9.6 Q8).
The child gets the Desk's environment without the passphrase and token names, stdin `/dev/null` and its own process
group. After `OTA_TIMEOUT` (2 hours) the Desk kills the group.

The run is "published" only when the script exits 0 AND prints its own line
`[e4-ota-publish] published <zip> as os-<canary>, version <version> on the 'stable' ring (ref ota/<canary>/version, was <x>)`.
The page shows the device line, `ota-notes-put`, `ota-release-put` (or "no signed manifest: an ordinary release"),
`ota-mark` and that line. A refusal shows the first `refusing:` or `REFUSING:` line in plain words, and Details shows
the raw output. The Desk chooses the words from that line and its indented next lines: the script names a mandatory
release's missing `.sig` on the second line. A missing previous link of the notes chain sends the operator to the maintainer's notes-only publish
(runbook §5). A ring that already offers a later version needs `--force`, which is not on the Desk. After a refused,
failed or ended run, "Retry the publish" runs the same command again. A published canary is never published again.

After a published run, the Desk saves the "published" record first. Then, still in the same slot, it reads the
store's marker. A restart or a failure during that read cannot offer the publish again; the marker reads unreadable:
`bash -c '. "$1" && export S3_ENDPOINT S3_REGION S3_BUCKET S3_ACCESS_KEY S3_SECRET_KEY && exec "$2" ota-check s3' _ <conf> <agent>`,
with `NOWHERE_OTA_VERSION_REF=ota/<canary>/version`, bounded by `AGENT_TIMEOUT`. Only that child shell sources the
conf. The Desk reads the result with the script's own `read_ring` grammar: a version, absent, or unreadable. The page
shows "The store's marker reads <v>", and "Phones see it within 15 minutes of <time>". If the marker is not the
version, the page says "Read it again in a few minutes; never publish again to make it take". "Read the marker again"
(`POST .../ota/<dev>/readback`) reads it again and never publishes.

A canary publish is not the canary pass. The fleet publish below waits for the pass file, and step 10 still reads
`canary-pass/<version>` (see "Source and images").

### The fleet (`NWP-20261225-23`)

Design: `docs/release-desk.md` §9.2 step 7, §9.5 slice 8 (part 2) and §9.6 Q8. The section "Publish the OTA: the
fleet" follows the canary. It lists every release device that is not the canary, each with its own state: waiting
for the canary's smoke pass, ready, running, published with its marker, or refused with its words. A device shows
"Publish the OTA of <dev>" only when no OTA publishes and all of these hold:

1. The canary resolves, as above.
2. The device has no "published" record. The Desk never publishes a device again.
3. `editions/endospore/canary-pass/<version>` is in the Desk's checkout (`ENDOSPORE_REPO`). The version comes from
   the canary's signed target-files zip. Until the file is there, the device reads "Waiting for the canary's smoke
   pass". The maintainer records the pass with the form of
   [The canary passed](#the-canary-passed-the-maintainer) (§9.2 step 6), or an operator writes the file by hand
   (runbook §5, step 3).
4. The device passed the last Verify.
5. The device's installer manifest has a placed `.sig`.
6. `NOWHERE_OTA_STORE_CONF` names a file.
7. `<dev>-ota_update-<BN>.zip` is in the device's release dir.
8. The device's signed target-files zip holds the canary's version.

Item 3 reads the checkout only, never `origin/main`. `canary-guard.sh` runs inside `e4-ota-publish.sh` from that
checkout and reads the pass file there. A pass file on `origin/main` alone would open a button that the guard then
refuses. The Desk does not judge the file's contents: the guard does, and the page shows its refusal in plain words.
The page takes no lock for the fleet: item 3 is a file test.

The button runs the canary's fixed command with the fleet device's own zip and the canary's version:

    bash <ENDOSPORE_REPO>/editions/endospore/build/e4-ota-publish.sh --device <dev> <zip> <version> \
         <NOWHERE_OTA_STORE_CONF> <NOWHERE_AGENT>

It adds no flag, ever. `--without-canary` stays the maintainer's terminal command (§9.6 Q8). The slot, the freshness
check, the record (`results/<BN>/ota-<dev>.json`), Details, Retry, the marker read-back and "Phones see it within 15
minutes of <time>" are the canary's, per device. One device publishes at a time.

**One press publishes the fleet** (`NWP-20270107-17`). When two or more fleet devices are not published yet and all of
them are ready, one button stands under the section's heading: "Publish the fleet: <dev>, <dev>, ...". It sends
`POST /api/release/<BN>/fleet/publish`, with no body. The Desk publishes those devices one after another, in the
release's order. Each device gets the same fixed command, record and marker read-back as its own button gives. The
Desk checks each device again, the agent's freshness included, right before that device's publish. It holds its one
child slot from the first device to the last.

- The run stops at the first device that does not end "published". A device that is no longer ready ends "refused",
  with its words, and no command runs for it. The devices after it get no record and no command.
- The Desk retries nothing. The same press, made again, starts at the first device that is not published.
- While one of the devices left is not ready, the page does not offer the one press. The Desk refuses it with that
  device's words. Each ready device keeps its own button.
- With one device left, the page shows only that device's own button.

While an OTA publishes, the page offers no publish and no retry for any device, the canary included. "Read the marker
again" stays. When the OTA of another release publishes, the page names that device and that release. That page does
not reload by itself: reload it when the publish has ended.

The canary's publish and its pass stay separate presses. The one press never publishes the canary.

On a device named lynx, the button carries a reminder, and so does the one press when lynx is among its devices:
"Before lynx: read the lynx dev phone over adb (build, baked version, /data/nowhere/ota-auto), then adb kill-server
(runbook §5)." The Desk runs no adb.

## The canary passed (the maintainer)

Design: `docs/release-desk.md` §9.2 step 6, §9.3 "The maintainer's login" and "The checkout", §9.5 slice 8 part 1
(`NWP-20261225-22`) and §9.6 Q2 and Q8. The terminal path of `docs/release-runbook.md` §5 step 3 stays valid: the
operator can still write the file by hand. The section "The canary passed" follows the two OTA sections.

Every login sees the recorded pass, as its three lines, or "Waiting for the maintainer to record the canary's smoke
pass." Only the maintainer sees the form, and only after the canary's OTA record is "published". The form has two
fields: the build number, which the Desk fills with the release's build number, and the date, which is empty. The
button sends `POST /api/release/<BN>/canary-pass` with the body `{"build": "<BN>", "date": "YYYY-MM-DD"}` and no other
key. The gate answers 403 to every other login before the Desk reads the body (`MAINTAINER_ROUTES`). A body that is
not exactly those two keys, a build that is not 10 digits, or a date in another spelling or that is not a real day
(`2026-02-30`, `2026-1-05`) gets 400 "bad request".

The Desk takes its one child slot without waiting (409 "busy" when another task runs). Then it refuses, with fixed
words, and writes no file, unless all of these hold:

1. The release's canary (the `CANARY_DEVICES` line of `canary-guard.sh`) has a "published" OTA record. Step 5 comes
   before step 6.
2. The build is the release's build number.
3. The canary's signed target-files zip holds an `N.N.N` version. The Desk uses that version, never a typed one.
4. The date is not after today (UTC), and not before the UTC day of the canary's `published_utc`.
5. `git rev-parse HEAD` in the Desk's checkout (`ENDOSPORE_REPO`) is the release's commit. Put the checkout first.
6. `editions/endospore/canary-pass/` is a directory in the checkout. `canary-guard.sh` refuses a checkout without it.

The Desk then creates `editions/endospore/canary-pass/<version>` in its checkout, mode 0644, with exactly:

    canary <canary>
    build <BN>
    smoke pass <date>

It creates the file only when no file is there (`O_CREAT|O_EXCL`). When the same bytes are there, the reply is
"already recorded", and the Desk does not touch the file. When other bytes are there (a different date, a pass written
by hand, or a symlink), the Desk refuses: `a different pass is already recorded for <version>`. It never overwrites a
pass. The file stays untracked in the checkout. `canary-guard.sh` reads it when the fleet publishes from that checkout,
and the marker bump PR (§9.5 slice 13) commits it. `results/<BN>/canary-pass.json` records the result, the version,
the canary, the build, the date, the time and the login. `log.jsonl` gets one `canary-pass` line for each request.

A refusal writes no record. The page runs no child and takes no lock.

## Upload the images to R2 (`NWP-20261227-20`)

Design: `docs/release-desk.md` §9.2 step 7b and §9.5 slice 15. The terminal path of `docs/release-runbook.md` §6 stays
valid. A dl manifest's installer points at `https://dl.nowhere.mobile/endospore/<dev>/<version>/...`, and
`publish-installer.sh` refuses it until that zip is on R2. Step 10's push uploads to R2 too, but it comes after the
installers. So this section comes before "Publish the installer".

The button shows only when every release device has a placed `.sig`. Until then the section says "Place every
device's .sig before you upload the images to R2." The button sends `POST /api/release/<BN>/r2`, with no body. It
takes the Desk's one child slot without waiting (409 "busy" when another task runs). Then the Desk:

1. Reads the version and the commit from the signed target-files zips, as step 10 does.
2. Makes a detached worktree at the commit, and checks the commit's OTA marker against the version.
3. Runs `bash <worktree>/ci/publish-images.sh endospore <version> <tree>/releases/<BN>`, the dry run, and parses
   it as step 10 does. The script comes from the release commit's worktree, not from the checkout. When it is not clean, the Desk refuses with "The images dry run did not pass:" and the dry
   run's own line. Nothing is uploaded.
4. Runs the same command with `--r2`. The page gives no field to the argv, and the child gets no `PUBLISH_TOKEN`.

The upload is "uploaded" only when the script exits 0, prints exactly one `[images] r2 verified <name> <key>` or
`[images] r2 already in R2 <name> <key>` line for each device's factory and webfactory zip at
`endospore/<dev>/<version>/<name>`, and prints `[images] r2 published endospore <version> build <BN>: <2xN> objects`.
Any other end is "failed". Its cause is the first `[images] ` line that is not one of the script's documented lines,
or the exit code. The worktree is removed in every case. The record is `results/<BN>/r2.json` (the objects, the
times, the result), the output is `r2.out` (Details, `/release/<BN>/details/r2`), and `log.jsonl` gets one
`r2-upload` line. After a refused, failed or ended run, "Retry the upload" runs it again. The script never overwrites
an object, so a rerun only verifies what is there.

**While it runs (`NWP-20261223-17`).** The section shows how far the upload has got, under "The Desk is uploading the
images to R2.":

- "Step 1 of 2: checking the images before the upload. Nothing is sent yet." while the dry run runs.
- "Step 2 of 2: uploading. 3 of 10 files are on R2 (5.4 GB of 17.9 GB)." while the `--r2` run runs. The byte totals
  show only when the dry run gave the size of every object.
- "Uploading now: <name> (1.9 GB), for 2m 10s." for the file the script has started and not yet verified.
- "started <time>, running for <duration>".

The Desk reads this from the script's documented lines as the child writes them (`asset <name> <bytes>`, `r2
uploading`, `r2 verified`, `r2 already in R2`) and counts only this release's objects. It keeps it in memory for the
page alone: the record, the output and the log are written at the end of the run, as before, and are unchanged. The
script prints nothing inside one file, so the count moves once a file; the "for" time shows that the file in flight
is still being sent.

| Words | When |
| --- | --- |
| The images are on R2. | The upload holds every object |
| The Desk refused the upload. Nothing was uploaded. | A check before the upload refused it, with the reason |
| The upload failed. Read Details. | The script ran, and its report is not complete |
| The run ended without a result. Ask the maintainer. | The Desk stopped during the run |

## Publish the installer (`NWP-20261225-24`)

Design: `docs/release-desk.md` §9.2 step 8, §9.3 "A path to the storefront box", §9.4 row "Installer" and checks 4
and 5, §9.5 slice 10 and §9.6 Q6. The terminal path of `docs/release-runbook.md` §6 stays valid. The section "Publish
the installer" follows the OTA sections and comes before Public checks. It shows one row per device: its last result,
the gate it waits on, and its button.

The section needs `NOWHERE_DESK_INSTALLER_SSH` and `NOWHERE_DESK_INSTALLER_KEY` (Install, steps 3 and 7). Without
them, it says which one is missing and offers nothing. A device's button shows only when all of these hold, in this
order:

1. The device's installer manifest has a placed `.sig`. The Desk reads it once, at most 4096 bytes.
2. The Desk reads the manifest once. Its sha256 is the sha256 of the bytes the Desk gave out for signing.
3. The manifest's `ota.version`, image size and image sha256 can be read.
4. The device's signed target-files zip holds that same version.
5. The canary gate (§9.4 check 4). The canary is the device `canary-guard.sh` names. Its installer waits for its OTA
   record on this Desk to read "published" (the section above). A fleet device waits for `canary-pass/<version>`, in
   the checkout or on `origin/main`.
6. The manifest's `images[0].url` is a dl URL of this device (a dl release) or a storefront path under
   `/install/endospore/<dev>/` (a storefront release). Anything else is refused.
7. The webfactory zip matches the manifest's size and sha256 (§9.4 check 5). This holds for both kinds of release.
   The page compares the size only. Every POST compares the size and the sha256.
8. A dl release only: `results/<BN>/r2.json` reads "uploaded" for this build and version and holds the device's
   webfactory key ([Upload the images to R2](#upload-the-images-to-r2-nwp-20261227-20)). Until then the row says "The
   images are not on R2 yet. Upload the images to R2 first." A storefront release is not gated.
9. The device has no "published" installer record.

The button sends `POST /api/release/<BN>/installer/<dev>/publish`, with no body. The Desk runs every check, takes its
one child slot without waiting (409 "busy" when another task runs), and runs every check again. Then it opens the zip
once. It checks that file's size and sha256 again on that open file, and sends the bytes of that same open file. It
runs exactly:

    ssh -F /dev/null -i <NOWHERE_DESK_INSTALLER_KEY> -o IdentitiesOnly=yes -o BatchMode=yes \
        -o StrictHostKeyChecking=yes -o ConnectTimeout=30 -T <NOWHERE_DESK_INSTALLER_SSH> \
        "publish-installer endospore <dev> <manifest bytes> <sig bytes> <zip bytes|->"

stdin carries the manifest, the `.sig` and then the zip, in reads of 1 MiB. A dl release sends no zip, and its last
count is `-`. `-F /dev/null` keeps a user ssh config (`SendEnv`, another key, another host) out of the command. The
child gets the Desk's environment without the passphrase and token names, and its own process group. After
`INSTALLER_TIMEOUT` (1 hour) the Desk kills the group. `FORCE=1` is not on the Desk: no argv carries it, and the
storefront's forced command gives the publisher only `PATH` and `LANG`.

The run is "published" only when ssh exits 0 AND the output holds the publisher's own line
`publish: OK -- endospore/<dev> build <BN> is live and verified at the origin`. The page shows each `publish: ` line
and the indented `image` and `served` lines. Details (`/release/<BN>/details/installer-<dev>`) shows the raw output.
Any other end shows its cause in plain words:

| Cause | The page says |
| --- | --- |
| exit 100 | The storefront refused the command: its forced command is not installed, or it is not this version |
| exit 101 | The storefront received less or more than the Desk declared. Retry |
| exit 102 | Another publish runs on the storefront. Retry later |
| exit 255 | ssh could not connect, or the storefront's host key is unknown |
| "is already published with a different zip" | Rebuild under a new build number. `FORCE=1` is not on the Desk |
| "upload it first", exit not 0 | The images are not on R2 yet. Upload the images to R2 first |
| another `publish: ` line, exit not 0 | publish-installer.sh refused. Read Details |
| exit 0 without the OK line | Nothing is taken as published. Read Details |

After a refused, failed or ended run, "Retry the publish" runs the same command again. A published installer is never
published again. The record is `results/<BN>/installer-<dev>.json`, and the output is `installer-<dev>.out`.

## Public checks (`NWP-20261217-29`)

Design: `docs/release-desk.md` §9.2 step 9, §9.4 check 6 and §9.5 slice 11. After the Desk places a device's `.sig`,
the release page shows "Run the public checks" for that device, in the section "Public checks" after "Publish the
installer". A device without a placed `.sig` shows "after its signature is placed". The Desk makes the requests itself,
from the build host, to the installer base in `NOWHERE_DESK_INSTALLER_BASE` (Install, step 3); check c of a dl release
goes to the dl host instead. These are the four fetches of `docs/release-runbook.md` §7:

| Check | Request | Pass |
| --- | --- | --- |
| a | `GET <base>/install/endospore/<dev>/manifest.json` | HTTP 200, and its `build` is the release's build number. |
| b | `GET <base>/install/endospore/<dev>/manifest.json.sig` | HTTP 200. |
| c | `HEAD` the signed manifest's `images[0].url` (the manifest on disk): a dl URL as it is, a storefront path as `<base>` + the path | HTTP 200, and `Content-Length` is `images[0].size` of the signed manifest on disk. |
| d | No request: it compares the bodies of a and b | The edge's manifest is byte for byte the manifest on disk, and its sha256 is the Desk's handout record (`handouts/<BN>/<dev>`). The edge's `.sig` is byte for byte the placed `.sig` file. |

Each check is judged alone, so a failed check never hides another. Check c never reads the edge's manifest: the
size and the URL come from the signed manifest on disk. The image URL must be this device's dl URL
(`https://dl.nowhere.mobile/endospore/<dev>/<version>/<dev>-webfactory-<build>.zip`, or the same path on the host that
`NOWHERE_DL_BASE` names, with no port, userinfo, query or fragment), or a storefront path that starts with
`/install/endospore/<dev>/` and holds no `..`, `//`, `?`, `#` or scheme. Anything else fails check c ("image URL not on
the installer path") and the Desk does not request it. The Desk follows no redirect: a redirect is a failure that names
both URLs.
It adds no query to a URL, because the check is about what the edge serves. It reads at most 1 MiB of a manifest and
4096 bytes of a `.sig`, and no body of a `HEAD`. It reads one byte more than each limit. A body longer than its
limit fails its check ("edge body is over its cap"), so the Desk never compares a cut body with the bytes on disk.
Each request has a 30-second timeout.

The page shows the last run of each device as four lines, green or red. A red line shows its reason and its URL.
The Desk writes the last run to `results/<BN>/public-<dev>.json` and one log line with `pass` or `fail` and the
failed check ids. It never writes an edge body to a file, a reply or the log. The checks take the Desk's one child
slot, so a run during another task gets 409 "busy". They do not change the release's state.

A red check d with a correct origin means that the edge serves other bytes. Read again after a minute. If it stays
red, the edge needs a purge, and the purge is Chester's (Cloudflare). The fetch by hand from outside, runbook §7,
stays valid.

## Source and images (`NWP-20261219-03`)

Design: `docs/release-desk.md` §9.2 step 10, §9.5 slice 12 and §9.6 Q7 (a). The terminal path of
`docs/release-runbook.md` §8b and §8c stays valid. The section "Source and images" follows "Public checks". It
shows "Run the dry runs" only when all of these hold:

1. The release record names a full 40-character commit.
2. Every device of the release has a public-check pass on this Desk (`results/<BN>/public-<dev>.json`, checks a to d).
3. `editions/endospore/canary-pass/<version>` is in the checkout (`ENDOSPORE_REPO`) or in its `origin/main`.
4. The version comes from the signed target-files zips (`SYSTEM/etc/nowhere-ota-version`), and every zip names the
   record's commit. The operator never types the version.

Item 3 stands in for "every device's OTA is published". The fleet publish (step 7) reads the same pass file, in the
checkout only, as step 6's gate. This step does not read step 7's OTA records.

The `origin/main` lookup of item 3 starts `git`, so it runs only under `CHILD_LOCK`. While another child holds the
lock, the page and the POSTs start no `git`. They use an earlier lookup's pass, or they refuse as busy.

**The dry runs.** One child at a time, under `CHILD_LOCK`. The Desk runs `git fetch`. It then makes a DETACHED
worktree of the commit under `<state>/worktrees/`. It requires the worktree's `HEAD` to be the commit. It requires
`git show HEAD:core/vendor-common/etc/nowhere-ota-version` to be the version of the signed build. It then runs, in the
worktree, the CHECKOUT's scripts:

```
PUBLISH_VERSION=<version> bash <checkout>/ci/publish-source.sh endospore
bash <checkout>/ci/publish-images.sh endospore <version> <tree>/releases/<BN>
```

The page shows what §8b and §8c tell the operator to read. For the source: `[publish] docs: ... unclassified 0;
links OK`, `secret-scan: clean`, and no `!!` block. For the images: each device's factory, OTA and webfactory asset
with its size and sha256, and the checksum file. Each webfactory sha256 must equal the pin of the device's signed
manifest. A missing or malformed signed manifest makes the run unclean. The parser reads both report shapes of
`ci/publish-images.sh`: the asset, route, sha256, manifest and readiness lines that it prints since `NWP-20261219-04`,
and the asset and sha256sum lines of an older copy. A `readiness ... blocked` line makes the run unclean. A refusal
shows in plain words, and its raw lines are behind Details.

**GitHub main's history.** The Desk reads GitHub main of `nowhere-mobile/endospore` without a token. It looks for
`Publish endospore <version> (source: nowhere-phone@<commit12>)` anywhere in that history, not only at its head. One
match means "source already published": the push skips the source and publishes the images. Two matches, a snapshot
of the same version from another commit, or a history the Desk cannot read in full each refuse. A snapshot of the
version from another commit refuses even when this commit's snapshot is also on main, on any page. `publish-images.sh`
counts the version's snapshots on every page and refuses two, so the Desk and the script agree on one target.

**Push.** The page shows a password field and Push only on the private socket, and only when the last dry run was
clean and ran for the same commit, version, images dir, devices and scripts. A source half that is not clean is
allowed only when GitHub main already holds the snapshot. Before the push the Desk runs
`sh <checkout>/editions/endospore/build/sitting-guard.sh <Desk pid>`. If another process of the signing user runs, for
example an agent session or a CI run started in a shell, the Desk refuses with the guard's words. End that process, then
push again. The Gitea runner's jobs run as another user (`ci/act_runner.service`), so the guard does not name them.
The push then runs `publish-source.sh --push` with `PUB_REMOTE=https://github.com/nowhere-mobile/endospore.git`, and
then `publish-images.sh --push`. It repeats the marker check before each push. It stops at the first failure.

**The token.** The token reaches only the two `--push` children, as `PUBLISH_TOKEN` in their environment. It is never
in a file, the state dir, a log, a reply, an error page or an argv. The Desk captures the children's output in memory
and replaces the token with `[token]` before it writes or shows the output. The Desk drops its copy when the session
ends. No other child gets a `PUBLISH_TOKEN` or a `PUBLISH_REPLACE_HISTORY`, even one the Desk inherited.

**It worked when.** The page shows the source's `[publish] pushed endospore <version> to ... (main)`,
`no change since last publish` or "source already published", and the images' `[images] published ...` or
`already published ...` line, with the start, the end and the duration. An exit code 0 without its line is a failure.
The Desk records the result in `results/<BN>/publish.json` for step 11. Step 10 does not change what the release's
state reads: only the bump PR does ([State and log](#state-and-log)).

**Older releases.** The step works the same for any build number open on the Desk, 0.5.61 (`2026112204`) included. If
`releases/<BN>` is gone, the page says so and the images half does not run. The source half still runs, with the
version and commit the Desk kept in `results/<BN>/identity.json` while the signed zips were there. A source-only push
is allowed: §8b comes before §8c. Without a kept reading, the Desk refuses.

**Version order.** Publish the sources in version order, the oldest first. The Desk reads main's history (newest
first) before every run. When main already holds this release's snapshot, at its head or behind a newer one, the
source half reads "source already published" and runs no source push. `ci/publish-images.sh --push` also reads main's
whole history and targets that snapshot, so the images of an older release publish after a newer source
(`NWP-20261219-03`). The Desk refuses one case before any child runs. "newer": main holds no snapshot of this release
and its head is a newer release's. A source push would put an older tree over a newer one. So 0.5.61 after 0.5.62
works for images and source-only runs when 0.5.61's snapshot is on main, and is refused when it is not.

The Desk removes the worktree after every run, success or failure (`git worktree remove --force`, then
`git worktree prune`), before it frees `CHILD_LOCK`.

## The marker bump PR (`NWP-20261224-16`)

Design: `docs/release-desk.md` §9.2 step 11, §9.3 "A Gitea token, for step 11", §9.5 slice 13 and §9.6 Q9 and Q10.
The terminal path of `docs/release-runbook.md` §8 stays valid. The section "The marker bump PR" follows "Source and
images". Only the maintainer sees its form: one field for the work ID, "Suggest a work ID" and "Open the bump PR". The
Desk suggests the work ID (`NWP-YYYYMMDD-NN`, Q10). The maintainer keeps it or edits it. The worklog row stays the
assistant's.

**The suggested work ID** (`NWP-20270107-05`). Under the field, the page shows the branch and the PR title that the ID
in the field gives. The two lines follow every edit. They are empty while the text is not a work ID.

- The page asks for a suggestion by itself, once for each load, when all of these hold: this release's last push is
  `published`, its bump PR is not made, and the Desk runs no child. "Suggest a work ID" asks at any other time.
- The suggestion fills the field only when the field is empty. It never replaces a typed ID. To get a new suggestion,
  empty the field first.
- `POST /api/release/<BN>/bump/suggest` has no body. The Desk checks step 10's four checks, then runs `git fetch`. It
  reads `worklog.md` on `origin/main`, the commit subjects of origin's branches, and the remote's branch names.
- The suggestion is one more than the highest ID of today's UTC date in those three, or `01` when there is none. It
  is never an ID from a gap: somebody can hold that ID and not have pushed it.
- When a read fails, the Desk suggests nothing and says so. It also suggests nothing when `99` is taken.
- The request holds the Desk's one child slot for some seconds. While another child runs, it answers 409 `busy`.
- It writes no record and calls no Gitea API. `log.jsonl` gets one `bump-suggest` line.

The Desk does not see an ID that somebody reserved for today and that is nowhere on the remote. The suggestion does
not reserve an ID. For these reasons the field stays editable.

The Desk refuses, with fixed words and no write, unless all of these hold:

1. Step 10's four checks hold (the section "Source and images", items 1 to 4). The version is the signed build's.
2. The three Gitea lines are in the env file (Install, step 3).
3. After `git fetch`, the marker on `origin/main` is the version. A higher marker answers `already bumped: <x>`, and
   the Desk opens no PR. A lower marker refuses.

The next marker is the version with its last number raised by one. All of the rest runs under `CHILD_LOCK`:

- **The branch.** `<work id in lowercase>-ota-marker-<next>`. When it does not exist, the Desk makes it from `main`
  with ONE commit of Gitea's contents API (`POST /repos/<owner>/<name>/contents`). The commit's message is
  `<work id>: bump the OTA marker to <next> after <version>`. The commit sets `core/vendor-common/etc/nowhere-ota-version`
  to `<next>` and a newline, against `origin/main`'s blob sha. It adds `editions/endospore/canary-pass/<version>`
  when `origin/main` does not have it. When the branch exists, the Desk uses it only if both files already hold
  exactly those bytes. Otherwise it refuses: `a branch of that name holds other content`. It never forces a branch.
- **The PR.** The Desk uses an open PR from that branch to `main`, or it opens one, with the commit's message as its
  title. The description holds step 10's It-worked lines from `results/<BN>/publish.json` (its push, never its dry
  run), or `Not run yet: <which>` for each half that has not run, as runbook §8 asks. It also holds the pass file's
  three lines. It says why the Desk made the branch through the contents API and not with a git push: a push gives
  the token to a child. It ends with the sentence "The worklog row is the assistant's (docs/release-desk.md §9.6
  Q10)."
- **After the PR.** The Desk removes the checkout's `canary-pass/<version>` only when git says that the file is
  untracked (`git ls-files --error-unmatch` exits 1). It never touches a tracked file. The page then shows the PR's
  link, or the refusal. `results/<BN>/bump.json` records the result, the branch, the next marker, the PR's address
  (only when it is on the API base's own scheme, host and port), the time and the login. `log.jsonl` gets one `bump`
  line. After the Desk removes an untracked pass file, step 10's item 3 finds no pass file until the PR merges, so
  "Source and images" and the bump form stay closed until then. Run step 10 before the bump.

**The token.** Only `gitea_call()` reads `NOWHERE_DESK_GITEA_TOKEN`. It sends it as `Authorization: token <t>` to
the API base and to no other host. It follows no redirect. No child of the Desk inherits the token: `child_env()`
removes its name, and every child starts with `child_env()` (preflight, verify, the signing session, the agent's
signature check, the freshness check and git). The Desk never runs `git push`, because a push would put the token on a child's argv or in its
environment. The token is never in a file of the state dir, a log line, a reply or a page.

## State and log

- `NOWHERE_DESK_STATE` (default `~/.local/state/nowhere-release-desk`, mode 0700) holds the open releases, the last
  preflight and verify output, the handout hashes, and each release's signing session: `results/<BN>/sign.json`
  (the device states and the result) and `results/<BN>/sign.out` (the script's output). Neither holds the
  passphrase. `results/<BN>/public-<dev>.json` holds the last public checks of a device. `results/<BN>/publish.json`
  holds step 10's last dry run and push, `publish-dry.out` and `publish-push.out` their output, and
  `identity.json` the version and commit read from the signed zips. None of them holds the token.
  `results/<BN>/checkout.json` holds the last put of the release checkout.
  `results/<BN>/build.json` holds each device's build: its state, unit, times, the three line checks, the reason and
  the login that queued it. `results/<BN>/build-<dev>.out` holds the unit's output.
  `results/<BN>/ota-<dev>.json` holds a device's OTA publish (the canary's or a fleet device's) and its last marker
  read, and `ota-<dev>.out` the script's output. Neither holds the store conf's contents.
  `results/<BN>/installer-<dev>.json` holds a device's last installer publish: its result, its `publish: ` lines and
  its refusal. `installer-<dev>.out` holds ssh's output. Neither holds a manifest, a `.sig` or the key.
  `results/<BN>/bump.json` holds the last marker bump: its result, branch, next marker and PR address. It never
  holds the Gitea token.
- The release's state reads "done" only after the marker bump PR exists: `results/<BN>/bump.json` of that release
  holds the result opened, reused or already bumped (`docs/release-desk.md` §9.2, `NWP-20261226-11`). Before that,
  a release with every `.sig` placed reads "manifests signed". A refused bump does not change that state. The bump
  PR's description names step 10's lines, or names the half of step 10 that has not run.
- `log.jsonl` in that directory is append-only. Each line has the time, the Tailscale login, the action, the build
  number, the device and the result. It never holds manifest bytes, signature bytes or a child's output.
- Other settings: `ENDOSPORE_TREE` and `ENDOSPORE_REPO` (the same defaults as `sign-release.sh`; `ENDOSPORE_REPO`
  names the release worktree of Install, step 6), `NOWHERE_AGENT`
  (default `/tmp/agent_host`), `NOWHERE_DESK_INSTALLER_BASE` (no default; the public checks need it).

The Desk runs one child at a time: the Open form's fetch, a checkout, the start of a build, a preflight, a verify, a
signature check, a signing session, one device's OTA publish or its marker read, a fleet run (one device after another),
the canary pass, the R2 upload, one device's installer publish, the public checks of one device, step 10's dry runs or
push, or the marker bump and its work ID suggestion. It answers a second request with 409 "busy", with one exception: a
signature placement waits for the signature placement before it, for up to `SIG_QUEUE_WAIT` (600 seconds). The page also
sends the files of one drop one after another. A signature that arrives during a preflight, a verify or a signing
session still gets 409 "busy" at once.

## Known limits

- **The socket.** The Desk listens on a Unix socket in `/run/user/<uid>`. That directory is mode 0700 and the
  socket is mode 0600. Only the signing user and root can connect. No other local user can send a false
  `Tailscale-User-Login` header. There is no port that another user can take while the Desk is down, because no
  other user can make a file in `/run/user/<uid>`. This does not close root: root on the build host can connect to
  the socket and can read the memory of every process. The TCP fallback (`127.0.0.1:8770`) keeps the old limit:
  any local user can connect to it or take the port. For this reason the Desk does not mark a TCP port private.
  Stage 5 adds the passphrase, so the Desk refuses Sign (403) and shows no passphrase field unless the server is
  marked private, which only the Unix socket sets. The GitHub token of "Source and images" follows the same rule.
- **The signing output.** The Desk reads the device lines of `sign-release.sh` (`== <dev>: finalize`,
  `== <dev> RELEASE DONE`, `sign-release: <dev> FAILED`, and the summary) and its prompt. The suite pins each literal
  against the real script.
- **The preflight's output.** The Desk reads the `PREFLIGHT` lines of `sign-release.sh --preflight-only` from
  standard output. If the script writes them elsewhere, every preflight shows red. The stub in the suite pins the
  line format.

## Tests

    python3 editions/endospore/release-desk/test_release_desk.py
    python3 editions/endospore/release-desk/test_release_desk.py --mutate

The suite runs the real handler on 127.0.0.1 and on a Unix socket, against stub scripts and a stub agent. `--mutate` breaks one guard at a
time and requires the named test to fail. No test reaches a real Gitea: the bump tests replace `gitea_call()` with a
fake that holds branches, files and PRs, and one test runs the real `gitea_call()` against a local `http.server`.
No test reaches a storefront: the installer tests put a stub `ssh` first on `PATH`. It records its argv, its
environment's names and its stdin, and answers as each test asks.

`MUTJOBS=<n>` makes `--mutate` judge `n` broken copies at once (unset means one at a time; CI passes `$(nproc)`).
The verdicts print in the order of `MUTANTS`. Each copy runs the whole suite. At import, the suite sets `HOME` to an
empty directory and `NOWHERE_DESK_STATE` to a path that is never created, both inside its temp root. Every test then
restores those values, never the real ones. After the run, a guard waits for the Desk's worker threads and fails the
run when either sentinel holds a write. It also fails when the invoking Desk state dir gains a fixture-login log line
or a fixture-BN entry (`NWP-20261227-18`). The guard only reads that dir.
A run stopped by SIGTERM, SIGHUP or SIGINT (for example by `timeout`) kills its live copies and removes its temp
root before it exits.
