#!/usr/bin/env python3
"""KidVid USB auto-sync watcher (Mac mini).

Run by LaunchAgent com.davidgeorgehope.kidvid-usb-sync every StartInterval
seconds with --once. Each pass:

  1. Lists iOS devices attached over USB only (idevice_id -l; Wi-Fi paired
     devices such as David's iPhone Duo are never listed).
  2. Ignores every UDID that is not in the allowlist config.
  3. For a newly attached allowlisted iPhone (or one whose list/library
     changed, or whose retry timer expired): checks KidVid is installed
     (installs only when missing and auto_install is on, never downgrades),
     then tops up the phone's configured list over USB.
  4. The top-up is additive: it copies only titles from lists/<label>.txt
     that are missing on the phone, with --remove-existing-content false.
     It never deletes anything on the phone. (scripts/push-library-to-ios.sh
     replaces the whole Documents folder and is meant for manual full
     re-pushes, so it is deliberately not called unattended.)

Usage:
  kidvid-usb-sync.py --once [--dry-run]   one pass (LaunchAgent uses this)
  kidvid-usb-sync.py --status            print per-device state
  kidvid-usb-sync.py --forget UDID       clear a device's state (forces re-sync)

Environment overrides (tests): KIDVID_USB_CONFIG, KIDVID_USB_STATE_DIR,
KIDVID_USB_LOG, KIDVID_USB_REPO, KIDVID_IDEVICE_ID, KIDVID_DEVICECTL,
KIDVID_STAGE_SCRIPT, KIDVID_USB_NOW.
"""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

HOME = os.path.expanduser("~")
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.environ.get("KIDVID_USB_REPO") or os.path.abspath(os.path.join(HERE, "..", ".."))
CONFIG = os.environ.get("KIDVID_USB_CONFIG") or os.path.join(HERE, "kidvid-usb-devices.json")
STATE_DIR = os.environ.get("KIDVID_USB_STATE_DIR") or os.path.join(
    HOME, "Library", "Application Support", "kidvid-usb-sync")
LOG = os.environ.get("KIDVID_USB_LOG") or os.path.join(HOME, "Library", "Logs", "kidvid-usb-sync.log")
LOG_MAX_BYTES = 2 * 1024 * 1024

UDID_RE = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}$|^[0-9A-Fa-f]{40}$")
LOCKED_PAT = re.compile(
    r"locked|passcode|password protected|kAMDMobileImageMounterDeviceLocked|"
    r"DeviceLocked|not.*trusted|Pairing dialog|trust this computer",
    re.I)


def now():
    v = os.environ.get("KIDVID_USB_NOW")
    return float(v) if v else time.time()


def log(msg):
    line = "%s %s" % (datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z"), msg)
    print(line, flush=True)
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        if os.path.exists(LOG) and os.path.getsize(LOG) > LOG_MAX_BYTES:
            os.replace(LOG, LOG + ".1")
        with open(LOG, "a") as f:
            f.write(line + "\n")
    except OSError as e:
        print("log write failed: %s" % e, file=sys.stderr)


def which(name, candidates):
    for c in candidates:
        if c and os.path.exists(c) and os.access(c, os.X_OK):
            return c
    return shutil.which(name)


def tool(env, name, candidates):
    return os.environ.get(env) or which(name, candidates) or name


IDEVICE_ID = lambda: tool("KIDVID_IDEVICE_ID", "idevice_id", ["/opt/homebrew/bin/idevice_id", "/usr/local/bin/idevice_id"])
DEVICECTL = lambda: tool("KIDVID_DEVICECTL", "devicectl", ["/usr/bin/devicectl"])
STAGE = lambda: os.environ.get("KIDVID_STAGE_SCRIPT") or os.path.join(REPO, "scripts", "stage-480.sh")


class CmdError(Exception):
    def __init__(self, msg, output="", locked=False):
        super().__init__(msg)
        self.output = output
        self.locked = locked


def run(args, timeout, ok_rc=(0,)):
    env = dict(os.environ)
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    try:
        p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           timeout=timeout, env=env, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise CmdError("timeout after %ss: %s" % (timeout, " ".join(args[:4])))
    except OSError as e:
        raise CmdError("cannot run %s: %s" % (args[0], e))
    out = p.stdout.decode("utf-8", "replace")
    if p.returncode not in ok_rc:
        raise CmdError("exit %s: %s" % (p.returncode, " ".join(args[:5])), out,
                       locked=bool(LOCKED_PAT.search(out)))
    return out


# ---------------------------------------------------------------- config

def load_config(path=CONFIG):
    with open(path) as f:
        cfg = json.load(f)
    devs = {}
    for d in cfg.get("devices", []):
        udid = str(d.get("udid", "")).strip()
        if not UDID_RE.match(udid):
            raise ValueError("bad udid in config: %r" % udid)
        if d.get("platform", "ios") != "ios":
            # Android KidVid is frozen (David, 2026-12-17); never act on Android.
            continue
        label = str(d.get("label", "")).strip()
        if not re.match(r"^[A-Za-z0-9_-]+$", label):
            raise ValueError("bad label for %s: %r" % (udid, label))
        devs[udid.upper()] = {
            "udid": udid,
            "label": label,
            "list": d.get("list") or "lists/%s.txt" % label,
            "auto_install": bool(d.get("auto_install", False)),
            "sync": bool(d.get("sync", True)),
        }
    cfg["_by_udid"] = devs
    return cfg


def allowed(cfg, udid):
    return cfg["_by_udid"].get(udid.strip().upper())


# ---------------------------------------------------------------- state

def state_path():
    return os.path.join(STATE_DIR, "state.json")


def load_state():
    try:
        with open(state_path()) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {"devices": {}}


def save_state(st):
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = state_path() + ".tmp"
    with open(tmp, "w") as f:
        json.dump(st, f, indent=2, sort_keys=True)
    os.replace(tmp, state_path())


class PassLock:
    """Non-blocking exclusive lock so overlapping passes never run together."""

    def __init__(self):
        self.fh = None

    def __enter__(self):
        os.makedirs(STATE_DIR, exist_ok=True)
        self.fh = open(os.path.join(STATE_DIR, "pass.lock"), "w")
        try:
            fcntl.flock(self.fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            self.fh.close()
            self.fh = None
            return False
        return True

    def __exit__(self, *a):
        if self.fh:
            fcntl.flock(self.fh, fcntl.LOCK_UN)
            self.fh.close()


# ---------------------------------------------------------------- discovery

def usb_udids(timeout):
    out = run([IDEVICE_ID(), "-l"], timeout)
    res = []
    for line in out.splitlines():
        s = line.strip()
        if UDID_RE.match(s):
            res.append(s)
    return res


# ---------------------------------------------------------------- device queries

def devicectl_json(args, timeout):
    fd, path = tempfile.mkstemp(prefix="kidvid-usb-", suffix=".json")
    os.close(fd)
    try:
        try:
            run([DEVICECTL()] + args + ["--json-output", path, "--timeout", str(timeout)], timeout + 10)
        except CmdError as e:
            # devicectl still writes an error JSON sometimes; prefer stderr text.
            raise e
        with open(path) as f:
            return json.load(f)
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


def installed_app(udid, bundle, timeout):
    """Return (version, build) if KidVid is installed, else None."""
    d = devicectl_json(["device", "info", "apps", "--device", udid], timeout)
    for a in d.get("result", {}).get("apps", []):
        if a.get("bundleIdentifier") == bundle:
            return (str(a.get("version", "")), str(a.get("bundleVersion", "")))
    return None


FILE_ROW = re.compile(r"^(Documents/\S.*?)\s{2,}.*?(\s\S.*)?$")


def device_videos(udid, bundle, timeout):
    """Return dict basename -> is_zero_kb for Documents/kidvid/videos/*.mp4."""
    out = run([DEVICECTL(), "device", "info", "files", "--device", udid,
               "--domain-type", "appDataContainer", "--domain-identifier", bundle,
               "--timeout", str(timeout)], timeout + 10)
    vids = {}
    for line in out.splitlines():
        m = re.match(r"^Documents/kidvid/videos/(.+?\.mp4)\s{2,}", line, re.I)
        if not m:
            continue
        zero = bool(re.search(r"\sZero KB\s", line))
        vids[m.group(1)] = zero
    return vids


# ---------------------------------------------------------------- install

def app_info(app):
    info = {}
    try:
        with open(os.path.join(app, "Info.plist"), "rb") as f:
            p = plistlib.load(f)
        info["bundle"] = p.get("CFBundleIdentifier")
        info["version"] = str(p.get("CFBundleShortVersionString", ""))
        info["build"] = str(p.get("CFBundleVersion", ""))
    except Exception as e:
        info["error"] = "unreadable Info.plist: %s" % e
        return info
    prof = os.path.join(app, "embedded.mobileprovision")
    if os.path.exists(prof):
        try:
            raw = subprocess.run(["security", "cms", "-D", "-i", prof], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, timeout=30).stdout
            pp = plistlib.loads(raw)
            exp = pp.get("ExpirationDate")
            if exp:
                info["expires"] = exp.replace(tzinfo=datetime.timezone.utc).timestamp()
        except Exception:
            pass
    return info


def vtuple(v):
    return tuple(int(x) if x.isdigit() else 0 for x in str(v).split("."))


def pick_install_app(cfg, bundle):
    best = None
    for c in cfg.get("install_app_candidates", []):
        app = os.path.expanduser(c)
        if not os.path.isdir(app):
            continue
        i = app_info(app)
        if i.get("bundle") != bundle:
            continue
        if i.get("expires") and i["expires"] < now():
            log("install candidate %s: provisioning expired; skip" % app)
            continue
        if best is None or (vtuple(i["version"]), vtuple(i["build"])) > (vtuple(best[1]["version"]), vtuple(best[1]["build"])):
            best = (app, i)
    return best


# ---------------------------------------------------------------- library

def read_list(path):
    names = []
    with open(path) as f:
        for line in f:
            s = line.strip()
            if s and not s.startswith("#"):
                names.append(s)
    return names


def sha_file(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        h.update(f.read())
    return h.hexdigest()[:16]


def library_fingerprint(names):
    """Hash of the configured list plus the mtime/size of each title's 720p
    source on the mini (or its Drive-fetched cache copy)."""
    lib = os.environ.get("KIDVID_LIBRARY") or os.path.join(HOME, "Movies", "KidVid_720")
    fetch = os.environ.get("KIDVID_720_CACHE") or os.path.join(HOME, "Library", "Caches", "kidvid-720")
    h = hashlib.sha256()
    for n in sorted(names):
        h.update(n.encode())
        for base in (lib, fetch):
            p = os.path.join(base, n)
            if os.path.exists(p):
                st = os.stat(p)
                h.update(("|%d|%d" % (st.st_mtime, st.st_size)).encode())
                break
    return h.hexdigest()[:16]


def stage_titles(names, timeout):
    stage_parent = tempfile.mkdtemp(prefix="kidvid-usb-stage-")
    fd, sel = tempfile.mkstemp(prefix="kidvid-usb-sel-", suffix=".txt")
    with os.fdopen(fd, "w") as f:
        f.write("\n".join(names) + "\n")
    try:
        try:
            run([STAGE(), stage_parent, sel], timeout)
        except CmdError as e:
            log("stage warnings: %s %s" % (e, (e.output or "")[-300:].strip()))
        vids = os.path.join(stage_parent, "kidvid", "videos")
        staged = sorted(n for n in (os.listdir(vids) if os.path.isdir(vids) else []) if n.lower().endswith(".mp4"))
        return stage_parent, staged
    finally:
        os.unlink(sel)


def copy_additive(udid, bundle, stage_parent, timeout):
    run([DEVICECTL(), "device", "copy", "to", "--device", udid,
         "--domain-type", "appDataContainer", "--domain-identifier", bundle,
         "--source", stage_parent, "--destination", "Documents",
         "--remove-existing-content", "false", "--timeout", str(timeout)], timeout + 30)


def launch_app(udid, bundle, timeout):
    run([DEVICECTL(), "device", "process", "launch", "--device", udid, bundle,
         "--timeout", str(timeout)], timeout + 10)


# ---------------------------------------------------------------- per-device

def manual_lock_path(label):
    status_dir = os.environ.get("KIDVID_IOS_SYNC_STATUS_DIR") or "/tmp/kidvid-ios-sync"
    return status_dir, os.path.join(status_dir, "%s.lock" % label)


def pid_alive(pid):
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def lock_holder(lock):
    """PID holding lock if alive, else 0 (missing, unreadable or stale)."""
    try:
        with open(lock) as f:
            pid = int(f.read().strip() or "0")
    except (OSError, ValueError):
        return 0
    return pid if pid_alive(pid) else 0


def manual_push_running(label):
    """True if scripts/push-library-to-ios.sh holds its per-phone lock."""
    return lock_holder(manual_lock_path(label)[1]) != 0


def claim_manual_lock(label):
    """Write our PID into push-library-to-ios.sh's per-phone lock so a manual
    push started meanwhile sees it and exits. Returns False if someone else
    holds it. Uses O_EXCL so two claimers cannot both win."""
    status_dir, lock = manual_lock_path(label)
    os.makedirs(status_dir, exist_ok=True)
    for _ in range(2):
        try:
            fd = os.open(lock, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
        except FileExistsError:
            if lock_holder(lock):
                return False
            try:
                os.unlink(lock)  # stale lock from a dead process
            except OSError:
                return False
            continue
        with os.fdopen(fd, "w") as f:
            f.write(str(os.getpid()))
        return True
    return False


def release_manual_lock(label):
    _, lock = manual_lock_path(label)
    try:
        with open(lock) as f:
            pid = int(f.read().strip() or "0")
        if pid == os.getpid():
            os.unlink(lock)
    except (OSError, ValueError):
        pass


def manual_lock_lost(label):
    """True if the per-phone lock we claimed is now held by another live PID
    (e.g. a manual push that raced us)."""
    holder = lock_holder(manual_lock_path(label)[1])
    return holder not in (0, os.getpid())


def handle(cfg, dev, dst, dry, t):
    """Returns new status string."""
    label, udid = dev["label"], dev["udid"]
    if dry:
        if manual_push_running(label):
            log("%s (%s): manual push-library-to-ios.sh is running; would wait" % (label, udid))
            return "busy"
        return _handle(cfg, dev, dst, dry, t)
    if not claim_manual_lock(label):
        log("%s (%s): manual push-library-to-ios.sh is running; will retry later" % (label, udid))
        return "busy"
    try:
        return _handle(cfg, dev, dst, dry, t)
    finally:
        release_manual_lock(label)


def _handle(cfg, dev, dst, dry, t):
    label, udid = dev["label"], dev["udid"]
    bundle = cfg.get("bundle_id", "com.kidvid.ios")
    ctimeout = int(cfg.get("command_timeout_sec", 120))
    tag = "%s (%s)" % (label, udid)

    try:
        app = installed_app(udid, bundle, ctimeout)
    except CmdError as e:
        if e.locked:
            log("%s: locked or not trusted; will retry in %ss" % (tag, cfg.get("locked_retry_sec", 60)))
            return "locked"
        log("%s: cannot query apps: %s %s" % (tag, e, e.output[-200:].strip()))
        return "failed"

    if app is None:
        if not dev["auto_install"]:
            log("%s: KidVid not installed and auto_install is off" % tag)
            return "failed"
        cand = pick_install_app(cfg, bundle)
        if not cand:
            log("%s: KidVid not installed and no usable signed KidVid.app candidate" % tag)
            return "failed"
        if dry:
            log("%s: DRY-RUN would install %s (%s)" % (tag, cand[0], cand[1]["version"]))
            return "dry-run"
        log("%s: KidVid missing; installing %s (%s build %s)" % (tag, cand[0], cand[1]["version"], cand[1]["build"]))
        if manual_lock_lost(label):
            log("%s: manual push started meanwhile; will retry later" % tag)
            return "busy"
        try:
            run([DEVICECTL(), "device", "install", "app", "--device", udid, cand[0],
                 "--timeout", str(ctimeout * 5)], ctimeout * 5 + 10)
        except CmdError as e:
            log("%s: install failed%s: %s %s" % (tag, " (locked)" if e.locked else "", e, e.output[-300:].strip()))
            return "locked" if e.locked else "failed"
        app = installed_app(udid, bundle, ctimeout)
        if app is None:
            log("%s: install reported ok but app not listed" % tag)
            return "failed"
        log("%s: installed KidVid %s (%s)" % (tag, app[0], app[1]))
    else:
        cand = pick_install_app(cfg, bundle)
        note = ""
        if cand and (vtuple(cand[1]["version"]), vtuple(cand[1]["build"])) > (vtuple(app[0]), vtuple(app[1])):
            note = "; newer candidate %s available (no unattended upgrade/re-sign flow)" % cand[1]["version"]
        log("%s: KidVid installed %s (%s)%s" % (tag, app[0], app[1], note))

    if not dev["sync"]:
        return "ok"

    list_path = dev["list"] if os.path.isabs(dev["list"]) else os.path.join(REPO, dev["list"])
    if not os.path.exists(list_path):
        log("%s: list %s missing" % (tag, list_path))
        return "failed"
    names = read_list(list_path)
    fp = sha_file(list_path) + ":" + library_fingerprint(names)
    if not names:
        log("%s: list %s empty; nothing to sync" % (tag, list_path))
        dst["fingerprint"] = fp
        return "ok"
    dst["fingerprint_now"] = fp

    try:
        have = device_videos(udid, bundle, ctimeout)
    except CmdError as e:
        if e.locked:
            log("%s: locked while listing files; will retry" % tag)
            return "locked"
        log("%s: cannot list app files: %s %s" % (tag, e, e.output[-200:].strip()))
        return "failed"

    missing = [n for n in names if n not in have or have.get(n)]
    log("%s: list %d titles, on phone %d videos, missing %d" % (tag, len(names), len(have), len(missing)))
    if not missing:
        dst["fingerprint"] = fp
        return "ok"
    if dry:
        log("%s: DRY-RUN would copy %d missing titles additively: %s" % (tag, len(missing), ", ".join(missing[:5]) + (" ..." if len(missing) > 5 else "")))
        return "dry-run"

    stage_parent, staged = stage_titles(missing, int(cfg.get("sync_timeout_sec", 14400)))
    try:
        staged_missing = [n for n in missing if n in staged]
        if not staged_missing:
            log("%s: staging produced none of the %d missing titles" % (tag, len(missing)))
            return "failed"
        if manual_lock_lost(label):
            log("%s: manual push started meanwhile; will retry later" % tag)
            return "busy"
        try:
            copy_additive(udid, bundle, stage_parent, int(cfg.get("sync_timeout_sec", 14400)))
        except CmdError as e:
            log("%s: copy failed%s: %s %s" % (tag, " (locked)" if e.locked else "", e, e.output[-300:].strip()))
            return "locked" if e.locked else "failed"
        # devicectl can return before copied files settle; poll like
        # push-library-to-ios.sh does, up to settle_timeout_sec.
        settle_deadline = time.time() + int(cfg.get("settle_timeout_sec", 600))
        still = list(staged_missing)
        locked_during_settle = False
        while True:
            try:
                after = device_videos(udid, bundle, ctimeout)
                still = [n for n in staged_missing if n not in after or after.get(n)]
                locked_during_settle = False
            except CmdError as e:
                # Transient listing failure: keep polling until the deadline.
                log("%s: listing during settle failed%s: %s" % (tag, " (locked)" if e.locked else "", e))
                locked_during_settle = e.locked
            if not still or time.time() >= settle_deadline:
                break
            time.sleep(int(cfg.get("settle_poll_sec", 15)))
        not_staged = [n for n in missing if n not in staged]
        if still or not_staged:
            log("%s: sync incomplete; still missing %d (not staged %d)" % (tag, len(still), len(not_staged)))
            return "locked" if locked_during_settle else "partial"
        log("%s: synced %d titles additively" % (tag, len(staged_missing)))
        try:
            launch_app(udid, bundle, ctimeout)
        except CmdError as e:
            log("%s: launch after sync failed (non-fatal): %s" % (tag, e))
        dst["fingerprint"] = fp
        return "ok"
    finally:
        shutil.rmtree(stage_parent, ignore_errors=True)


def should_act(prev, attached_before, t, cfg, fp_now=None):
    if not attached_before:
        return True, "attached"
    status = prev.get("status")
    if status in ("ok",):
        if fp_now and prev.get("fingerprint") and fp_now != prev.get("fingerprint"):
            return True, "library changed"
        return False, ""
    if status == "dry-run":
        return True, "previous dry-run"
    if status == "locked":
        if t >= prev.get("last_attempt", 0) + int(cfg.get("locked_retry_sec", 60)):
            return True, "retry after locked"
        return False, ""
    if status == "busy":
        if t >= prev.get("last_attempt", 0) + int(cfg.get("locked_retry_sec", 60)):
            return True, "retry after manual push"
        return False, ""
    if status in ("failed", "partial", "running"):
        if t >= prev.get("last_attempt", 0) + int(cfg.get("failed_retry_sec", 900)):
            return True, "retry after %s" % status
        return False, ""
    return True, "unknown state"


def current_fp(dev):
    list_path = dev["list"] if os.path.isabs(dev["list"]) else os.path.join(REPO, dev["list"])
    if not os.path.exists(list_path):
        return None
    names = read_list(list_path)
    return sha_file(list_path) + ":" + library_fingerprint(names)


def one_pass(dry=False):
    cfg = load_config()
    t = now()
    with PassLock() as got:
        if not got:
            log("another pass holds the lock; skipping")
            return 0
        st = load_state()
        devs = st.setdefault("devices", {})
        dry_prev = json.loads(json.dumps(devs))
        try:
            present = usb_udids(int(cfg.get("command_timeout_sec", 120)))
        except CmdError as e:
            log("USB listing failed: %s" % e)
            return 1
        present_allowed = {}
        for u in present:
            d = allowed(cfg, u)
            if d is None:
                key = "ignored:" + u.upper()
                if not st.setdefault("ignored_logged", {}).get(key):
                    log("USB device %s is not on the KidVid allowlist; ignoring" % u)
                    st["ignored_logged"][key] = t
                continue
            present_allowed[d["udid"].upper()] = d

        # detach tracking
        for key, prev in devs.items():
            if prev.get("attached") and key not in present_allowed:
                prev["attached"] = False
                log("%s (%s): detached" % (prev.get("label", "?"), key))
        for key in list(st.get("ignored_logged", {})):
            if key.split(":", 1)[1] not in {u.upper() for u in present}:
                del st["ignored_logged"][key]

        for key, dev in present_allowed.items():
            prev = devs.get(key, {})
            was_attached = bool(prev.get("attached"))
            fp_now = current_fp(dev) if was_attached and prev.get("status") == "ok" else None
            act, why = should_act(prev, was_attached, t, cfg, fp_now)
            prev.update({"attached": True, "label": dev["label"]})
            devs[key] = prev
            if not act:
                continue
            log("%s (%s): %s%s" % (dev["label"], dev["udid"], why, " [dry-run]" if dry else ""))
            if not dry:
                prev["status"] = "running"
                prev["last_attempt"] = t
                save_state(st)
            try:
                status = handle(cfg, dev, prev, dry, t)
            except Exception as e:  # never crash-loop the agent
                log("%s (%s): unexpected error: %r" % (dev["label"], dev["udid"], e))
                status = "failed"
            if dry and status == "dry-run":
                # dry-run never records success, so the next real pass still acts
                prev["status"] = "dry-run"
            else:
                prev["status"] = status
            # Retry windows count from when the attempt finished, so a long
            # staging/copy run still waits the full retry delay.
            prev["last_attempt"] = now() if not os.environ.get("KIDVID_USB_NOW") else t
            prev.pop("fingerprint_now", None)
            log("%s (%s): result %s" % (dev["label"], dev["udid"], status))
        # Dry-run saves only the attach/detach + ignored-device bookkeeping so
        # an ignored device is logged once, but never a device result: a
        # dry-run must not make the next real pass skip a device.
        if dry:
            for key, prev in list(devs.items()):
                if key in dry_prev:
                    devs[key] = dry_prev[key]
                else:
                    devs.pop(key, None)
        save_state(st)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="KidVid USB auto-sync watcher")
    ap.add_argument("--once", action="store_true", help="run one pass (default)")
    ap.add_argument("--dry-run", action="store_true", help="report actions, change nothing on devices or in state")
    ap.add_argument("--status", action="store_true", help="print state and exit")
    ap.add_argument("--forget", metavar="UDID", help="clear saved state for a device")
    ap.add_argument("--check-config", action="store_true", help="validate config and exit")
    a = ap.parse_args(argv)
    if a.check_config:
        cfg = load_config()
        for d in cfg["_by_udid"].values():
            print("%s %s list=%s auto_install=%s sync=%s" % (d["label"], d["udid"], d["list"], d["auto_install"], d["sync"]))
        return 0
    if a.status:
        print(json.dumps(load_state(), indent=2, sort_keys=True))
        return 0
    if a.forget:
        st = load_state()
        st.get("devices", {}).pop(a.forget.upper(), None)
        save_state(st)
        return 0
    return one_pass(dry=a.dry_run)


if __name__ == "__main__":
    sys.exit(main())
