#!/usr/bin/env python3
"""The one way a script starts an engine out dir's Chromium.app (security ruling 2026-12-05).

Every out dir's Chromium.app has Darni's bundle identifier (com.rearc.browser) and its framework
holds "ReArc Safe Storage". Started as it is, it shares an identity with the owner's Darni: its
defaults, its privacy decisions, and its Keychain item. So no script under shell/scripts or
engine/tests starts it, or a copy of it, except through this file, which gives every launch:

  1. a QA copy: the app is cloned (cp -c) into a scratch folder under ~/Library/Caches/rearc-qa/,
     every CFBundleIdentifier in it (helpers and framework too) is rewritten from
     com.rearc.browser to ONE fixed QA identifier, com.rearc.qa.noai (QA_ID), and the copy is
     re-signed ad hoc. A copy with any other identifier is refused. One identifier, never a new
     one per script: macOS asks every new identifier (the app and its
     .framework.AlertNotificationService) for notification permission, on the owner's screen
     (orchestrator, 2026-12-05: 14 alerts from per-script identifiers);
  2. --use-mock-keychain --password-store=basic;
  3. a scratch profile (--user-data-dir) under ~/Library/Caches/rearc-qa/;
  4. the feature lists a shipped Darni's engine starts with (launch_features.shipped_feature_lists),
     unless the caller is the C ABI harness, which tests the bridge with its own lists and says so
     (`engine_lists_reason`; the scripts that do are pinned by test_engine_probe.py); and on
     every launch, the harness's too, NO_NOTIFICATION_FEATURES off: with SystemNotifications
     off the engine never makes its macOS notification bridge, whose dispatchers start the
     notification service at browser start to ask for permission
     (NotificationDispatcherMojo's constructor);
     and on every launch, the harness's too, the switches every Darni launch carries beside them
     (launch_features.shell_switches);
  4a. no launch while this Mac has a route to the IPv6 probe's address (IPV6_PROBE_ADDRESS):
     resolver rules do not cover that probe, so with a route it leaves the Mac. On by default in
     every launch (security, option (a), 2026-12-05); a caller that must reach the network on
     purpose says why (`allows_network_reason`, `exec --allows-network`), and every such caller
     is pinned with its reason by test_engine_probe.py;
  5. an environment without Google API keys or SSLKEYLOGFILE, crash dumps in the scratch folder
     and, unless the caller opts out (pinned the same way), a scratch home folder
     (CFFIXED_USER_HOME and HOME), so the copy reads and writes no preferences in the real home.

A caller may not pass the switches this file owns (--user-data-dir, the keychain switches, the
feature lists): `command` refuses them, so a later switch cannot undo one.

From Python (scripts run with python3 -I, so load it by its path):

    spec = importlib.util.spec_from_file_location("engine_probe", <shell/scripts>/engine_probe.py)
    scratch = engine_probe.scratch("closed-tab")
    copy = engine_probe.qa_copy(<out>/Chromium.app, scratch, "closed-tab")
    subprocess.Popen(engine_probe.command(copy, scratch / "profile", ["--headless=new", ...]),
                     env=engine_probe.environment(scratch))
    ...
    engine_probe.cleanup(scratch)

From bash or node (the engine replaces this process, so its pid is the engine's):

    engine_probe.py scratch --name NAME                    print a new scratch folder
    engine_probe.py copy --app APP --name NAME --into DIR  print the QA copy's path
    engine_probe.py exec --app COPY --profile DIR [--drop-disabled A,B] -- <switches> <url>
    engine_probe.py cleanup [--keep] DIR                   unregister the copy and remove DIR
    engine_probe.py route-guard --name NAME [--label L]    exit 3 when a route to the IPv6 probe exists
"""
import argparse
import importlib.util
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRATCH_ROOT = Path.home() / "Library/Caches/rearc-qa"
OWNER_ID = "com.rearc.browser"
QA_PREFIX = "com.rearc.qa."
# The one identifier of every QA copy. Already asked for notification permission once (the
# check-no-ai-components runs of 2026-12-05), so macOS does not ask again.
QA_ID = QA_PREFIX + "noai"
# Off on every launch: no macOS notification bridge, so no notification-permission request.
NO_NOTIFICATION_FEATURES = ("SystemNotifications", "NativeNotifications")
# The C ABI harness brings its own lists, but may not turn on what a shipped Darni turns off
# (security follow-up, 2026-12-05), except these, each to show that an engine lock holds without
# the shell's off list.
HARNESS_MAY_ENABLE = {
    "RemoveOldDownloadsFromHistory": "old_downloads kind, second run: the engine's own download history load "
                                     "(tab/067) keeps old rows with the feature on; the shell's off list is the second lock",
}
KEYCHAIN_SWITCHES = ("--use-mock-keychain", "--password-store=basic")
# Switches only this file passes. A caller's own would come later on the command line and win.
OWNED_SWITCHES = ("--user-data-dir", "--use-mock-keychain", "--password-store", "--enable-features", "--disable-features")
STRIPPED_ENVIRONMENT = ("GOOGLE_API_KEY", "GOOGLE_DEFAULT_CLIENT_ID", "GOOGLE_DEFAULT_CLIENT_SECRET", "SSLKEYLOGFILE")
LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/"
              "Support/lsregister")

_spec = importlib.util.spec_from_file_location("launch_features", HERE / "launch_features.py")
launch_features = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(launch_features)


class Refused(Exception):
    """A launch this file does not make."""


# ---- where -------------------------------------------------------------------------------------

def main_checkout():
    common = subprocess.check_output(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                     cwd=HERE, text=True).strip()
    return Path(common).parent


def default_out_dir():
    """REARC_ENGINE_OUT, else the release engine of the main checkout."""
    named = os.environ.get("REARC_ENGINE_OUT")
    return Path(named) if named else main_checkout() / "engine/chromium/src/out/ReArc-codecs-arm64"


def under_scratch_root(path):
    try:
        Path(path).resolve().relative_to(SCRATCH_ROOT.resolve())
        return True
    except ValueError:
        return False


def require_under_scratch_root(path, what):
    if not under_scratch_root(path):
        raise Refused(f"{what} {path} is not under {SCRATCH_ROOT}")


def scratch(name):
    """A new, empty folder under ~/Library/Caches/rearc-qa/."""
    check_name(name)
    SCRATCH_ROOT.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=name + ".", dir=SCRATCH_ROOT)).resolve()


# ---- the QA copy -------------------------------------------------------------------------------

def check_name(name):
    """A scratch folder's name: it names the folder only, never an identifier."""
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name or ""):
        raise Refused(f"a scratch folder's name is lower-case letters, digits and dashes, not {name!r}")
    return name


def is_qa_id(identifier):
    return identifier == QA_ID or identifier.startswith(QA_ID + ".")


def rewritten_id(identifier, qa):
    """Darni's (or Chromium's) identifier as the copy's: the same suffix after the QA one."""
    if identifier == OWNER_ID or identifier.startswith(OWNER_ID + "."):
        return qa + identifier[len(OWNER_ID):]
    if identifier.startswith("org.chromium."):
        return qa + "." + identifier[len("org.chromium."):]
    return identifier


def bundle_ids(app):
    """{Info.plist path: CFBundleIdentifier} of every bundle in the app."""
    found = {}
    for plist in sorted(Path(app).rglob("Info.plist")):
        try:
            data = plistlib.loads(plist.read_bytes())
        except Exception:
            continue
        if isinstance(data, dict) and "CFBundleIdentifier" in data:
            found[plist] = data["CFBundleIdentifier"]
    return found


def foreign_ids(app):
    """The identifiers in the app that are not a QA copy's: empty for a good copy."""
    return {str(path): ident for path, ident in bundle_ids(app).items() if not is_qa_id(ident)}


def rewrite_ids(app, qa):
    for plist in bundle_ids(app):
        data = plistlib.loads(plist.read_bytes())
        data["CFBundleIdentifier"] = rewritten_id(data["CFBundleIdentifier"], qa)
        plist.write_bytes(plistlib.dumps(data))


def qa_copy(app, into, name, sign=True):
    """Clone `app` into the folder `into` (under the scratch root) as a QA copy and return its path.
    `name` is the caller's (checked, for messages); the identifiers are always QA_ID's."""
    app = Path(app).resolve()
    into = Path(into).resolve()
    require_under_scratch_root(into, "the folder for the copy")
    if not (app / "Contents/Info.plist").is_file():
        raise Refused(f"no app at {app}")
    check_name(name)
    qa = QA_ID
    copy = into / app.name
    if copy.exists():
        raise Refused(f"{copy} exists already")
    into.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cp", "-cR", str(app), str(copy)], check=True)
    rewrite_ids(copy, qa)
    if sign:
        subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(copy)], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    left = foreign_ids(copy)
    if left:
        raise Refused(f"the copy keeps identifiers that are not a QA copy's: {left}")
    # A component (debug) build's libraries sit beside the app in the out dir: linked, not copied.
    for library in sorted(app.parent.glob("*.dylib")):
        link = into / library.name
        if not link.exists():
            link.symlink_to(library)
    return copy


def is_qa_copy(app):
    app = Path(app)
    plist = app / "Contents/Info.plist"
    if not plist.is_file() or not under_scratch_root(app):
        return False
    try:
        ident = plistlib.loads(plist.read_bytes()).get("CFBundleIdentifier", "")
    except Exception:
        return False
    return is_qa_id(ident) and not foreign_ids(app)


def executable(app):
    """The main executable of a QA copy (the C ABI harness writes its host there)."""
    app = Path(app)
    if not is_qa_copy(app):
        raise Refused(f"{app} is not a QA copy under {SCRATCH_ROOT} (engine_probe.qa_copy makes one)")
    name = plistlib.loads((app / "Contents/Info.plist").read_bytes()).get("CFBundleExecutable", "Chromium")
    return app / "Contents/MacOS" / name


# ---- the launch --------------------------------------------------------------------------------

def feature_switches(source=None, drop_disabled=(), add_disabled=()):
    """--enable-features and --disable-features as a shipped Darni's engine starts.

    drop_disabled: names a control run turns back on (each must be in the off list).
    add_disabled: names a run turns off as well."""
    enabled, disabled = launch_features.shipped_feature_lists(source if source is not None else launch_features.load())
    missing = [name for name in drop_disabled if name not in disabled]
    if missing:
        raise Refused(f"not in the shell's off list, so a control cannot take them out: {', '.join(missing)}")
    disabled = [name for name in disabled if name not in drop_disabled]
    disabled += [name for name in (*add_disabled, *NO_NOTIFICATION_FEATURES) if name not in disabled]
    return ["--enable-features=" + ",".join(enabled), "--disable-features=" + ",".join(disabled)]


def feature_names(value):
    """The names in a --enable-features/--disable-features value, without parameters or trials."""
    return [re.split(r"[:<]", item, 1)[0].lstrip("*") for item in value.split(",") if item]


def owned(switch):
    return any(switch == name or switch.startswith(name + "=") for name in OWNED_SWITCHES)


def every_launch_switches(source=None, drop=()):
    """The switches every Darni launch carries. drop: names a control run leaves out."""
    switches = launch_features.shell_switches(source if source is not None else launch_features.load())
    missing = [name for name in drop if name not in switches]
    if missing:
        raise Refused(f"no switch of the shell's, so a control cannot leave it out: {', '.join(missing)}")
    return [switch for switch in switches if switch not in drop]


def command(app, profile, extra=(), source=None, drop_disabled=(), add_disabled=(), engine_lists_reason=None,
            allows_network_reason=None, drop_switches=()):
    """The command line of one launch of a QA copy on a scratch profile. drop_switches: a control
    run's, left out of the switches every Darni launch carries.

    engine_lists_reason: only for the C ABI harness, which passes its own feature lists (the
    bridge as built). The launch then carries no shipped lists, and the caller's own
    --enable-features/--disable-features are allowed, but its --enable-features may not name a
    feature the shipped off list (or NO_NOTIFICATION_FEATURES) turns off, HARNESS_MAY_ENABLE
    excepted. The QA copy, keychain switches and scratch profile apply as to any launch.

    allows_network_reason: only for a launch that must reach the network on purpose (live pages);
    without it there is no launch while this Mac has a route to IPV6_PROBE_ADDRESS."""
    program = executable(app)
    require_under_scratch_root(profile, "the profile")
    if allows_network_reason:
        print(f"engine_probe: this launch may reach the network: {allows_network_reason}", file=sys.stderr)
    elif has_ipv6_route():
        raise Refused(f"this Mac has a route to {IPV6_PROBE_ADDRESS}, so the engine's IPv6 probe would reach the "
                      "network (a launch that must reach it says why: allows_network_reason)")
    for switch in extra:
        if owned(switch) and not (engine_lists_reason and switch.split("=", 1)[0] in ("--enable-features", "--disable-features")):
            raise Refused(f"{switch.split('=', 1)[0]} is the launcher's to pass")
    shells = every_launch_switches(source, drop_switches)
    if engine_lists_reason:
        _, shipped_off = launch_features.shipped_feature_lists(source if source is not None else launch_features.load())
        turned_on = [name for switch in extra if switch.startswith("--enable-features=")
                     for name in feature_names(switch.split("=", 1)[1])]
        forbidden = sorted({name for name in turned_on if name in shipped_off and name not in HARNESS_MAY_ENABLE}
                           | {name for name in turned_on if name in NO_NOTIFICATION_FEATURES})
        if forbidden:
            raise Refused(f"a shipped Darni turns these off; the harness may not turn them on: {', '.join(forbidden)}")
        # The harness's own lists, with the notification bridge off: its --disable-features are
        # joined into one, last (Chromium reads only the last one).
        own_off = [name for switch in extra if switch.startswith("--disable-features=")
                   for name in switch.split("=", 1)[1].split(",") if name]
        extra = [switch for switch in extra if not switch.startswith("--disable-features=")]
        off = own_off + [name for name in NO_NOTIFICATION_FEATURES if name not in own_off]
        return [str(program), f"--user-data-dir={Path(profile).resolve()}", *KEYCHAIN_SWITCHES, *shells, *extra,
                "--disable-features=" + ",".join(off)]
    features = feature_switches(source, drop_disabled, add_disabled)
    return [str(program), f"--user-data-dir={Path(profile).resolve()}", *KEYCHAIN_SWITCHES, *shells, *features, *extra]


def environment(folder, base=None, scratch_home=True):
    """The engine's environment: no Google keys, crash dumps in `folder`/crashes and, unless
    scratch_home is False, `folder`/home as its home (CFFIXED_USER_HOME and HOME)."""
    folder = Path(folder).resolve()
    require_under_scratch_root(folder, "the scratch folder")
    env = {key: value for key, value in (os.environ if base is None else base).items() if key not in STRIPPED_ENVIRONMENT}
    (folder / "crashes").mkdir(parents=True, exist_ok=True)
    env["BREAKPAD_DUMP_LOCATION"] = str(folder / "crashes")
    if scratch_home:
        (folder / "home").mkdir(parents=True, exist_ok=True)
        env["CFFIXED_USER_HOME"] = env["HOME"] = str(folder / "home")
    return env


# ---- before: no route out --------------------------------------------------------------------------

# The address Chromium's IPv6 reachability probe asks for. Resolver rules do not cover it: with a
# route to it, the probe leaves the Mac whatever --host-resolver-rules says.
IPV6_PROBE_ADDRESS = "2001:4860:4860::8888"


def has_ipv6_route(address=IPV6_PROBE_ADDRESS, run=None):
    """Whether this Mac has a route to `address`. `route` exits 0 either way, so only its
    "not in table" answer means no route."""
    answer = (run or subprocess.run)(["route", "-n", "get", "-inet6", address], capture_output=True, text=True)
    return "not in table" not in answer.stdout + answer.stderr


def route_guard(name, label=None, run=None):
    """Before a launch: stop the script (exit 3) when this Mac has a route to the IPv6 probe's
    address, so the engine's probe would reach the network. `name` is the script's, `label` the
    run's (printed in brackets when given)."""
    which = f" ({label})" if label else ""
    if has_ipv6_route(run=run):
        print(f"{name}: NOT LAUNCHED{which}: this Mac has a route to {IPV6_PROBE_ADDRESS}, so the engine's IPv6 probe "
              "would reach the network", file=sys.stderr)
        sys.exit(3)
    print(f'route guard{which}: no route to {IPV6_PROBE_ADDRESS} ("not in table")')


# ---- after -------------------------------------------------------------------------------------

def forget_defaults(identifier):
    """Remove a QA copy's own defaults domain from the real home. A scratch home does not keep
    every write out: Chromium sets LastRunAppBundlePath in its bundle's domain through cfprefsd,
    in the real ~/Library/Preferences, whatever CFFIXED_USER_HOME says (seen 2026-12-05). That is
    why the copy needs its own identifier, and why its domain is removed here."""
    if not is_qa_id(identifier) or not re.fullmatch(r"[A-Za-z0-9.-]+", identifier):
        raise Refused(f"{identifier} is not a QA copy's identifier")
    # Through the one defaults guard (QD-06), which also removes the emptied file `defaults
    # delete` leaves behind.
    guard = _defaults_guard()
    try:
        guard.delete_domain(identifier, run=subprocess.run, preferences=Path.home() / "Library/Preferences")
    except guard.Refused as refused:
        raise Refused(str(refused)) from None


def _defaults_guard():
    path = Path(__file__).resolve().parent / "release/defaults_guard.py"
    spec = importlib.util.spec_from_file_location("defaults_guard", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def cleanup(folder, keep=False):
    """Unregister every QA copy in the scratch folder from LaunchServices, forget their defaults,
    and remove the folder (unless keep)."""
    folder = Path(folder)
    if not folder.exists():
        return
    require_under_scratch_root(folder, "the folder to remove")
    for app in sorted(folder.glob("*.app")):
        if is_qa_copy(app):
            subprocess.run([LSREGISTER, "-u", str(app)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            forget_defaults(plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"])
    if not keep:
        shutil.rmtree(folder, ignore_errors=True)


# ---- for bash and node -------------------------------------------------------------------------

def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="action", required=True)
    make = commands.add_parser("scratch")
    make.add_argument("--name", required=True)
    copy = commands.add_parser("copy")
    copy.add_argument("--app", type=Path, required=True)
    copy.add_argument("--name", required=True)
    copy.add_argument("--into", type=Path, required=True)
    run = commands.add_parser("exec")
    run.add_argument("--app", type=Path, required=True, help="a QA copy")
    run.add_argument("--profile", type=Path, required=True)
    run.add_argument("--folder", type=Path, help="crashes and home go here (default: the profile's parent)")
    run.add_argument("--drop-disabled", default="", help="comma-separated: a control run's names, back on")
    run.add_argument("--allows-network", metavar="REASON", help="this launch reaches the network on purpose, because REASON")
    run.add_argument("--print", action="store_true", help="print the command line instead of starting it")
    run.add_argument("switches", nargs=argparse.REMAINDER)
    guard = commands.add_parser("route-guard", help="exit 3 (and say so) when this Mac has a route to the IPv6 probe's address")
    guard.add_argument("--name", required=True, help="the calling script's name, for the message")
    guard.add_argument("--label", help="the run's, printed in brackets")
    remove = commands.add_parser("cleanup")
    remove.add_argument("--keep", action="store_true", help="unregister the copy, keep the folder")
    remove.add_argument("folder", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.action == "scratch":
            print(scratch(args.name))
        elif args.action == "copy":
            print(qa_copy(args.app, args.into, args.name))
        elif args.action == "exec":
            switches = args.switches[1:] if args.switches[:1] == ["--"] else args.switches
            drop = [name for name in args.drop_disabled.split(",") if name]
            line = command(args.app, args.profile, switches, drop_disabled=drop, allows_network_reason=args.allows_network)
            env = environment(args.folder or args.profile.resolve().parent)
            if args.print:
                print("\n".join(line))
                return 0
            args.profile.mkdir(parents=True, exist_ok=True)
            os.execve(line[0], line, env)
        elif args.action == "route-guard":
            route_guard(args.name, args.label)
        elif args.action == "cleanup":
            cleanup(args.folder, keep=args.keep)
    except Refused as refusal:
        print(f"engine_probe: refused: {refusal}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
