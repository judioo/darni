"""Made-up window lists for prompt-window-watch.py (security PT-01): what its tests, and the tests
of the scripts that start a copy, read in place of this Mac's window server
(DARNI_WINDOW_LIST_FILE). No test reads the real window list."""
import json
from pathlib import Path

WATCH = Path(__file__).resolve().parents[1] / "prompt-window-watch.py"
ENVIRONMENT_LIST = "DARNI_WINDOW_LIST_FILE"
ENVIRONMENT_LOOK = "DARNI_PROMPT_WATCH"
STATUS_PROMPT = 77


def window(number, owner, title="", pid=None, exe=None, layer=0, bounds=(0, 0, 400, 300), onscreen=True):
    return {"id": number, "pid": pid if pid is not None else 1000 + number, "owner": owner,
            "exe": exe if exe is not None else f"/System/Library/CoreServices/{owner}.app/Contents/MacOS/{owner}",
            "title": title, "layer": layer, "bounds": list(bounds), "onscreen": onscreen}


def desktop():
    """A Mac with nothing asking: the Dock, the menu bar, a terminal and a notes window."""
    return [
        window(1, "Window Server", "Menubar", layer=24, bounds=(0, 0, 1728, 33)),
        window(2, "Dock", "Dock", layer=20, bounds=(0, 1040, 1728, 77)),
        window(3, "Terminal", "nightly — -zsh — 120×40", exe="/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
        window(4, "Notes", "Shopping list for Friday", exe="/System/Applications/Notes.app/Contents/MacOS/Notes"),
    ]


def local_network_prompt(number=511995, onscreen=True, bounds=(682, 100, 410, 400)):
    """The window of macOS's Local Network prompt, as it is listed: no title, layer 8."""
    return window(number, "UserNotificationCenter", "", pid=10245, layer=8, bounds=bounds, onscreen=onscreen,
                  exe="/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter")


def write_list(path, windows, titles_readable=True, alerts=None, alerts_readable=True):
    """`alerts`: Notification Centre's alert rows (`notification_alert`), none by default."""
    Path(path).write_text(json.dumps({"titles_readable": titles_readable, "windows": windows,
                                      "nc_alerts": list(alerts or []), "alerts_readable": alerts_readable}))
    return path


def notification_alert(identifier="NCAlert-0"):
    """The negative control of security N2: macOS's "“Darni” Notifications" request (Allow /
    Don't Allow) as it was on 2026-12-21, a row inside Notification Centre's window, which was
    there before. No window is new."""
    return {"id": identifier}


def add_alert(path, alert):
    """An alert row appears in Notification Centre."""
    data = json.loads(Path(path).read_text())
    data.setdefault("nc_alerts", []).append(alert)
    Path(path).write_text(json.dumps(data))


def add_window(path, new):
    """A window appears: what a stub copy does to raise a prompt."""
    data = json.loads(Path(path).read_text())
    data["windows"].append(new)
    Path(path).write_text(json.dumps(data))


def first_look(path):
    """A first look as the watch writes it, for a test of a script that only needs one to exist."""
    Path(path).write_text(json.dumps({"what": "darni prompt window look", "version": 1, "time": 0, "fake": str(path),
                                      "titles_readable": True, "windows": [], "named": []}))
    return str(path)


def then(path, windows, gone_pids=(), alerts=None):
    """A later look in the same run of the watch: the second look takes the first of these, the next
    the second, and so on (the last stays). `gone_pids`: processes that answer ESRCH at that look."""
    data = json.loads(Path(path).read_text())
    state = {"windows": windows, "gone_pids": list(gone_pids)}
    if alerts is not None:
        state["nc_alerts"] = list(alerts)
    data.setdefault("then", []).append(state)
    Path(path).write_text(json.dumps(data))


def gone(path, pids):
    """Processes that answer ESRCH at the first look of a run of the watch."""
    data = json.loads(Path(path).read_text())
    data["gone_pids"] = list(pids)
    Path(path).write_text(json.dumps(data))
