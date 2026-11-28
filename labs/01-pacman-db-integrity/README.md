# Lab 01: Pacman database integrity with AIDE

## What you will learn

- How to check that installed package files still match pacman's records.
- Why `pacman -Qkk` alone is **not** tamper-evident.
- How to put pacman's local database under AIDE and detect silent edits.
- How to review legitimate changes after `pacman -Syu` and re-baseline safely.

This lab is about **detection**, not prevention. AIDE is a tripwire: it makes
changes visible. It does not stop someone with root from changing files.

---

## The mental model

Pacman keeps its local inventory in `/var/lib/pacman/local`. Each installed
package has a directory containing:

| File | What it records |
| --- | --- |
| `desc` | package name, version, dependencies, install date |
| `files` | every path the package owns |
| `mtree` | size, mode, mtime, and SHA-256 of each packaged file |
| `install` | optional install script |
| `changelog` | optional changelog |

`pacman -Qkk` trusts `mtree`. If an attacker can edit `mtree` or `files`, they
can make a modified or extra file look legitimate. The database is the root of
trust for the check, so the database itself needs a separate integrity check.

AIDE hashes the database files and stores those hashes in a baseline. Later it
re-hashes the files and reports anything that changed.

```
trusted baseline (off-system copy)
        |
        v
AIDE database  --sha256-->  /var/lib/pacman/local
```

Both links matter. If the baseline is only stored on the same disk, an attacker
with root can replace the baseline too. Keep a copy off-system.

---

## Before you start

- Arch Linux with `pacman`.
- Root access.
- Ideally a system you believe is clean. A baseline only proves "nothing has
  changed since this point"; it cannot prove the system was clean when the
  baseline was made.
- This lab creates `/etc/aide-pacman.conf`, `/var/lib/aide/*`, and
  `/var/log/aide/*`. It does **not** modify `/var/lib/pacman`.

If you are setting up a new machine, finish the install, apply all updates,
reboot, and only then create the baseline.

## Outline

1. Run pacman's built-in checks: `pacman -Dk` and `pacman -Qkk`.
2. Install AIDE.
3. Install the scoped config and helper scripts.
4. Create the first baseline.
5. Run a check.
6. Run the disposable tampering demo.
7. After a real upgrade: review the diff, then accept a new baseline.
8. Optionally enable the daily timer.
9. Protect the baseline and its checksum off-system.

---

## Step 1: Check what pacman already knows

Check the local database for internal consistency:

```bash
sudo pacman -Dk
```

Expected:

```text
No database errors have been found!
```

Now check the installed files against each package's `mtree`:

```bash
sudo pacman -Qkk
```

To check one package:

```bash
sudo pacman -Qkk pacman
```

Typical output:

```text
backup file: pacman: /etc/pacman.conf (Modification time mismatch)
backup file: pacman: /etc/pacman.conf (Size mismatch)
backup file: pacman: /etc/pacman.conf (SHA256 checksum mismatch)
pacman: 426 total files, 0 altered files
```

How to read it:

- `backup file:` means pacman knows this is a config file. Local edits are
  expected and are **not** counted as altered.
- `altered files` counts non-backup mismatches: missing files, wrong
  permissions, changed content, and so on.
- Run it as root. Otherwise files such as `/etc/shadow` cannot be read and you
  get `failed to calculate SHA256 checksum` warnings.

Useful variations:

```bash
# Only show packages that are not clean
sudo pacman -Qkk | grep -vE ': [0-9]+ total files, 0 altered files$'

# Check one package in detail
sudo pacman -Qkk openssh
```

This is a good first pass, but remember: the hashes it compares against live in
`/var/lib/pacman/local`. That is the file set AIDE will protect.

---

## Step 2: Install AIDE

On Arch, AIDE is currently in the AUR. Build it as your normal user:

```bash
sudo pacman -S --needed base-devel git

git clone https://aur.archlinux.org/aide.git
cd aide
makepkg -si
```

If you use an AUR helper, `paru -S aide` or `yay -S aide` is equivalent.

Check it:

```bash
aide --version
```

The AUR package installs `/etc/aide.conf`, which is a full-system example. It
also **excludes** `/var/lib/pacman`, because that directory changes on every
package operation. For this lab we use a separate, tightly scoped config
instead of editing the distro config.

---

## Step 3: Install the lab files

From this lab directory:

```bash
cd labs/01-pacman-db-integrity

sudo install -Dm600 aide-pacman.conf /etc/aide-pacman.conf
sudo install -Dm755 scripts/init.sh   /usr/local/sbin/aide-pacman-init
sudo install -Dm755 scripts/check.sh  /usr/local/sbin/aide-pacman-check
sudo install -Dm755 scripts/accept.sh /usr/local/sbin/aide-pacman-accept

sudo install -Dm644 systemd/aide-pacman-check.service /etc/systemd/system/
sudo install -Dm644 systemd/aide-pacman-check.timer   /etc/systemd/system/
sudo systemctl daemon-reload
```

The config watches only `/var/lib/pacman/local`:

```text
/var/lib/pacman/local PACMAN
```

`PACMAN` records permissions, owner, group, size, mtime, ctime, and a SHA-256
hash of each file. That includes every `desc`, `files`, and `mtree`.

Check the config syntax at any time with:

```bash
sudo aide --config-check --config /etc/aide-pacman.conf
```

---

## Step 4: Create the baseline

```bash
sudo aide-pacman-init
```

This runs `aide --init`, moves the new database to
`/var/lib/aide/aide-pacman.db.gz`, and writes its SHA-256 to
`/var/lib/aide/aide-pacman.db.sha256`.

Record the hash and copy both files somewhere independent:

```bash
sudo sha256sum /var/lib/aide/aide-pacman.db.gz

# Example: copy to mounted offline media
sudo cp /var/lib/aide/aide-pacman.db.gz \
        /var/lib/aide/aide-pacman.db.sha256 \
        /path/to/offline/media/
```

The checksum file contains a relative filename, so it still works after the
pair has been copied:

```bash
cd /path/to/offline/media
sha256sum --check aide-pacman.db.sha256
```

Label the copy with the date and hostname. The checksum on the same disk is
only a convenience; it is not tamper evidence against root.

---

## Step 5: Run a check

```bash
sudo aide-pacman-check
```

Expected:

```text
AIDE: clean - pacman database matches the baseline.
```

The script first verifies the AIDE database against its checksum, then runs:

```bash
aide --check --config /etc/aide-pacman.conf
```

Exit codes are AIDE's:

| Exit | Meaning |
| --- | --- |
| `0` | no differences |
| `1` | added entries |
| `2` | removed entries |
| `4` | changed entries |
| `3`, `5`, `6`, `7` | combinations of the above |
| `14` and up | AIDE/configuration error |

---

## Step 6: See it detect tampering safely

Do **not** edit your real pacman database to test this. Use the disposable demo:

```bash
./scripts/demo.sh
```

It copies a few package entries into a temporary directory, builds a baseline,
then simulates an attacker who:

1. edits a package's `desc`,
2. adds a path to the package's `files` list to hide a backdoor,
3. drops a rogue file into the database directory,
4. deletes another package's `mtree`.

The report looks like this:

```text
AIDE found differences between database and filesystem!!

Summary:
  Added entries:   1
  Removed entries: 1
  Changed entries: 4

Added entries:
f+++++++++++++++: .../local/<package>/rogue

Removed entries:
f---------------: .../local/<spare>/mtree

Changed entries:
d > ... m...    : .../local/<package>
f > ... m...H   : .../local/<package>/desc
f > ... m...H   : .../local/<package>/files
d < ... m...    : .../local/<spare>
```

`H` means a hash changed. `m` means mtime changed; `c` (ctime) may also appear
when enough time has passed between the baseline and the change. A directory
entry changes when a file is added or removed inside it, and package directory
entries change during upgrades. That is normal.

The demo prints the sandbox path. Inspect the report, then delete it with
`rm -rf <path>`.

---

## Step 7: What to do after a real package upgrade

A legitimate `pacman -Syu` changes `/var/lib/pacman/local`. AIDE **will** report
that. That is expected. The workflow is: review, then accept.

```bash
sudo pacman -Syu

# See what AIDE thinks changed
sudo aide-pacman-check
```

Cross-check against pacman's transaction log:

```bash
sudo tail -n 100 /var/log/pacman.log
```

Ask yourself:

- Do the changed package directories match the packages pacman just
  installed, upgraded, or removed?
- Are the file hashes under those packages expected to change?
- Is there any added or removed entry that no transaction explains?

If everything is explained:

```bash
sudo aide-pacman-accept
```

The script shows the diff, writes it to `/var/log/aide/`, and requires you to
type `ACCEPT`. It then archives the old database under
`/var/lib/aide/archive/`, writes a new baseline, and updates the checksum.

If anything is unexplained, **stop**. Do not accept. Investigate the package:

```bash
sudo pacman -Qkk <package>
sudo pacman -Qo <path>
```

Remember that `pacman -Qkk` also trusts the database, so a coordinated edit can
fool it. The AIDE diff is the independent signal.

---

## Step 8: Run it automatically

Enable the daily timer:

```bash
sudo systemctl enable --now aide-pacman-check.timer
systemctl list-timers aide-pacman-check.timer
```

Check results and failures:

```bash
sudo journalctl -u aide-pacman-check.service
sudo cat /var/log/aide/aide-pacman.log
```

Because the service exits non-zero when differences are found, a failed unit is
the signal. On a real machine, route that failure somewhere you will see it:
remote syslog, a monitoring agent, or an `OnFailure=` unit that sends mail.
A timer on the same machine is not an alert if the attacker can silence it.

You can also run the check manually after every upgrade instead of enabling the
timer. The important part is that a difference is reviewed, not ignored.

---

## Step 9: Protect the baseline

AIDE is only as trustworthy as its database and checksum:

- `/var/lib/aide` and `/var/log/aide` are root-only (`0700`).
- The database is mode `0600`.
- `aide-pacman-check` verifies the database checksum before every check.
- Keep an independent copy of the database and checksum off-system.
- Send reports off-system if you care about a root-level attacker.
- If you suspect root compromise, boot from trusted media and run the check
  from there. Do not trust the on-disk `aide` binary or baseline.
- Full-disk encryption, Secure Boot, and timely updates are separate controls.
  AIDE does not replace them.

If you need to know *what* changed, not just *that* it changed, also keep a
copy of the pacman database itself:

```bash
sudo tar -C /var/lib/pacman -czf \
  /var/lib/aide/pacman-local-$(date -u +%Y%m%dT%H%M%SZ).tar.gz local
```

That copy is for forensics, not for the integrity check. Store it off-system
too.

---

## What this lab does and does not cover

It **does** detect:

- edits to package metadata (`desc`),
- edits to package file lists (`files`),
- edits to `mtree` hashes,
- added or removed package database entries,
- changes to permissions or ownership of database files.

It **does not**:

- prove the system was clean when the baseline was created,
- stop root from changing files,
- detect a root attacker who also replaces the AIDE database and checksum,
- monitor `/var/lib/pacman/sync` (the signed repo metadata, which changes on
  `pacman -Sy`),
- scan for vulnerable package versions or malware.

For package vulnerabilities, keep the system updated and consider a tool such
as `arch-audit`. For host hardening, use this lab as one layer, not the whole
plan.

---

## Cleanup

```bash
sudo systemctl disable --now aide-pacman-check.timer

sudo rm -f /etc/systemd/system/aide-pacman-check.service
sudo rm -f /etc/systemd/system/aide-pacman-check.timer
sudo systemctl daemon-reload

sudo rm -f /usr/local/sbin/aide-pacman-init
sudo rm -f /usr/local/sbin/aide-pacman-check
sudo rm -f /usr/local/sbin/aide-pacman-accept
sudo rm -f /etc/aide-pacman.conf

# Only remove the files this lab created, not other AIDE databases.
sudo rm -f /var/lib/aide/aide-pacman.db.gz
sudo rm -f /var/lib/aide/aide-pacman.db.sha256
sudo rm -f /var/lib/aide/pacman-local-*.tar.gz
sudo rm -rf /var/lib/aide/archive
sudo rm -f /var/log/aide/aide-pacman.log
sudo rm -f /var/log/aide/accept-*.log
```

Remove AIDE itself only if you installed it just for this lab:

```bash
sudo pacman -R aide
```

---

## Command cheat sheet

```bash
# Built-in checks
sudo pacman -Dk
sudo pacman -Qkk
sudo pacman -Qkk <package>

# AIDE
sudo aide --config-check --config /etc/aide-pacman.conf
sudo aide-pacman-init
sudo aide-pacman-check
sudo aide-pacman-accept

# Inspect the baseline checksum
cd /var/lib/aide && sha256sum --check aide-pacman.db.sha256

# Demo
./scripts/demo.sh
```

---

## References

- `man aide`, `man aide.conf`
- `man pacman` (see `--database --check` and `--query --check`)
- AIDE project: <https://aide.github.io/>
- Arch Wiki: <https://wiki.archlinux.org/title/AIDE>
