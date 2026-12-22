"""The shell's engine feature lists, read from ChromiumLaunchArguments.swift: one reader for every
script that launches or checks the engine with the lists a shipped Darni passes.

- `swift_list(source, name)`: the strings of one `static let <name> = [...]` list.
- `shell_feature_lists(source)`: (enabled, disabled) as the shell passes them. The off list is the
  shell's own names plus the engine's AI features (security NA-01).
- `shell_switches(source)`: the switches every launch carries beside the feature lists
  (`everyLaunchSwitches`). engine_probe.py adds them to every launch it makes.
- `ENGINE_OWN_ENABLED`: what the bridge's own launch (`ReArcEngineRun`, rearc_engine_abi.mm) adds to
  --enable-features. A script that launches the engine as Darni does adds these
  (`shipped_feature_lists`); engine/tests/check_feature_names.py reads them from the bridge.

Load it by its path, as the scripts run with `python3 -I` (no script folder on sys.path):

    spec = importlib.util.spec_from_file_location("launch_features", <shell/scripts>/launch_features.py)
"""
import re
from pathlib import Path

SWIFT = Path(__file__).resolve().parents[1] / "Sources/ReArc/Engine/ChromiumLaunchArguments.swift"
ENGINE_OWN_ENABLED = ("WebContentsDiscard", "UseSCContentSharingPicker")


def swift_list(source, name):
    """The strings of the Swift list `name` in `source`. ValueError when the list is not there."""
    match = re.search(r"static let %s(?::\s*\[String\])?\s*=\s*\[(.*?)\]" % re.escape(name), source, re.S)
    if not match:
        raise ValueError(f"{name} not found in the shell's launch arguments")
    return re.findall(r'"([^"]+)"', match.group(1))


def shell_feature_lists(source):
    """(enabled, disabled) as the shell passes them."""
    enabled = swift_list(source, "persistedProfileFeatureNames") + swift_list(source, "enabledEngineFeatureNames")
    disabled = swift_list(source, "disabledEngineFeatureNames") + swift_list(source, "noAIEngineFeatureNames")
    return enabled, disabled


def shell_switches(source):
    """The switches every Darni launch carries beside the feature lists. A shell from before the
    list (an old release's source, for an audit of it) passed none."""
    return swift_list(source, "everyLaunchSwitches") if "static let everyLaunchSwitches" in source else []


def shipped_feature_lists(source):
    """(enabled, disabled) as a shipped Darni's engine starts: the shell's lists, and the bridge's own."""
    enabled, disabled = shell_feature_lists(source)
    return enabled + list(ENGINE_OWN_ENABLED), disabled


def load(path=SWIFT):
    return Path(path).read_text(encoding="utf-8")
