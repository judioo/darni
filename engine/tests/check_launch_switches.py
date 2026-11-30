#!/usr/bin/env python3
"""The engine's launch-switch rules, tested without launching an engine (security
INCIDENT-2026-11-30-test-launch-egress.md, required 1): a release engine started without
ReArcEngineAllowTestSwitches has no resolver rules, so "dropped without the allow" is shown here,
by compiling the rules alone, never by a launch.

- 159 (tab/117 on): chrome/browser/rearc_bridge/rearc_launch_switches.h, the header
  ReArcEngineRun uses, compiled alone with a test main. REARC_TEST_ABI_HEADER_DIR or the
  engine/chromium checkout names it.
- 156: its rearc_engine_abi.mm keeps the rules inside the file, so ClassifyLaunchSwitch is cut
  out of it and compiled alone, and the drop rule is read from ReArcEngineRun's loop.
  REARC_156_SRC names the 156 tree (default: the main checkout's engine/chromium/src, found
  through git). The 156
  engine keeps --host-rules (closed by the shell in shipped bundles; no 156 patch, by ruling).

Nothing is launched, written outside a temporary folder, or read from the network."""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

TESTS = Path(__file__).resolve().parent
ENGINE = TESTS.parent
HEADER_DIR = Path(os.environ.get("REARC_TEST_ABI_HEADER_DIR", ENGINE / "chromium/src/chrome/browser/rearc_bridge"))
def main_checkout():
    """The repository's main checkout (a worktree's engine/chromium may be the 159 tree)."""
    common = subprocess.run(["git", "-C", str(TESTS), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            capture_output=True, text=True).stdout.strip()
    return Path(common).parent if common else ENGINE.parent


SRC_156 = Path(os.environ.get("REARC_156_SRC", main_checkout() / "engine/chromium/src"))

COMMON = r"""
#include <cassert>
#include <cstdio>
#include <string>
#include <vector>
static int checks = 0;
#define CHECK_EQ(a, b) do { if (!((a) == (b))) { std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #a " == " #b); return 1; } ++checks; } while (0)
"""

TEST_159 = COMMON + r"""
#include "rearc_launch_switches.h"
using rearc::LaunchSwitch;
static LaunchSwitch K(const char* a) { return rearc::ClassifyLaunchSwitch(a); }
int main() {
  // The test set, in both switch forms: dropped without the allow, kept with it.
  for (const char* name : {"load-extension", "disable-extensions-except", "host-resolver-rules", "host-rules",
                           "ignore-certificate-errors-spki-list", "rearc-test-no-ipv6-probe", "force-fieldtrials",
                           "force-fieldtrial-params", "log-net-log", "net-log-capture-mode"}) {
    for (const std::string& arg : {"--" + std::string(name) + "=x", "-" + std::string(name), "--" + std::string(name)}) {
      CHECK_EQ(K(arg.c_str()), LaunchSwitch::kTest);
      CHECK_EQ(rearc::ReleaseKeepsLaunchSwitch(K(arg.c_str()), false), false);
      CHECK_EQ(rearc::ReleaseKeepsLaunchSwitch(K(arg.c_str()), true), true);
    }
  }
  // Never kept, allowed or not.
  for (const char* arg : {"--ssl-key-log-file=/tmp/k", "-ssl-key-log-file=/tmp/k", "--proxy-server=x", "--no-sandbox",
                          "--remote-debugging-port=0", "--remote-debugging-pipe", "--force-first-run",
                          "--use-fake-dmserver", "--ignore-certificate-errors", "--enable-automation"}) {
    CHECK_EQ(K(arg), LaunchSwitch::kNever);
    CHECK_EQ(rearc::ReleaseKeepsLaunchSwitch(K(arg), true), false);
  }
  // Ordinary switches and non-switches are kept.
  for (const char* arg : {"--user-data-dir=/x", "--disable-features=A", "--enable-logging=stderr", "https://x.test",
                          "--host-resolver-rulesX=1", "--log-net-log-other=1"}) {
    CHECK_EQ(K(arg), LaunchSwitch::kKeep);
    CHECK_EQ(rearc::ReleaseKeepsLaunchSwitch(K(arg), false), true);
  }
  // The refusal a test runner asks for: only with "1" and a dropped test switch.
  CHECK_EQ(rearc::RefusesLaunch({"--host-resolver-rules"}, "1"), true);
  CHECK_EQ(rearc::RefusesLaunch({"--host-resolver-rules"}, nullptr), false);
  CHECK_EQ(rearc::RefusesLaunch({"--host-resolver-rules"}, "0"), false);
  CHECK_EQ(rearc::RefusesLaunch({}, "1"), false);
  // The probe's feature leaves every --disable-features, test run or not.
  std::vector<std::string> removed;
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--disable-features=A,ReArcIPv6ReachabilityProbe,B", &removed),
           std::string("--disable-features=A,B"));
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("-disable-features= ReArcIPv6ReachabilityProbe<Study ", &removed),
           std::string("-disable-features="));
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--disable-features=ReArcIPv6ReachabilityProbeX,C", &removed),
           std::string("--disable-features=ReArcIPv6ReachabilityProbeX,C"));
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--enable-features=ReArcIPv6ReachabilityProbe", &removed),
           std::string("--enable-features=ReArcIPv6ReachabilityProbe"));
  CHECK_EQ(removed.size(), size_t(2));
  CHECK_EQ(removed[1], std::string("ReArcIPv6ReachabilityProbe<Study"));
  // Chromium trims ASCII whitespace around each entry (base::TRIM_WHITESPACE): so does the strip
  // (security MERGE-tab-117-engine.md).
  removed.clear();
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--disable-features=\nReArcIPv6ReachabilityProbe", &removed),
           std::string("--disable-features="));
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--disable-features=A,ReArcIPv6ReachabilityProbe\r", &removed),
           std::string("--disable-features=A"));
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--disable-features=\v\fReArcIPv6ReachabilityProbe\t ,B", &removed),
           std::string("--disable-features=B"));
  CHECK_EQ(removed.size(), size_t(3));
  // A leading '*' makes the entry "use the default" in Chromium (RegisterOverride), which cannot
  // turn the probe off: it is left as it is, a different name.
  CHECK_EQ(rearc::WithoutIPv6ProbeFeature("--disable-features=*ReArcIPv6ReachabilityProbe", &removed),
           std::string("--disable-features=*ReArcIPv6ReachabilityProbe"));
  CHECK_EQ(removed.size(), size_t(3));
  // Only the kept test switch turns it off: it joins the last --disable-features, or a new one.
  std::vector<std::string> args = {"--disable-features=A", "-disable-features=B"};
  rearc::DisableIPv6Probe(args);
  CHECK_EQ(args[1], std::string("-disable-features=B,ReArcIPv6ReachabilityProbe"));
  args = {"--disable-features="};
  rearc::DisableIPv6Probe(args);
  CHECK_EQ(args[0], std::string("--disable-features=ReArcIPv6ReachabilityProbe"));
  args = {"--x"};
  rearc::DisableIPv6Probe(args);
  CHECK_EQ(args[1], std::string("--disable-features=ReArcIPv6ReachabilityProbe"));
  std::printf("159 launch-switch rules: %d checks PASS\n", checks);
  return 0;
}
"""

TEST_156 = COMMON + r"""
#include <algorithm>
#include <iterator>
#include <string_view>
namespace rearc {
@@FUNCTION@@
}
using rearc::LaunchSwitch;
int main() {
  for (const char* arg : {"--load-extension=x", "-disable-extensions-except=x", "--host-resolver-rules=MAP * ~NOTFOUND",
                          "--ignore-certificate-errors-spki-list=x"}) {
    CHECK_EQ(rearc::ClassifyLaunchSwitch(arg), LaunchSwitch::kTest);
  }
  for (const char* arg : {"--proxy-server=x", "--no-sandbox", "--remote-debugging-port=0", "--enable-automation"}) {
    CHECK_EQ(rearc::ClassifyLaunchSwitch(arg), LaunchSwitch::kNever);
  }
  // Known on 156 and accepted by ruling (closed by the shell's releaseArguments in shipped bundles).
  CHECK_EQ(rearc::ClassifyLaunchSwitch("--host-rules=MAP * x"), LaunchSwitch::kKeep);
  std::printf("156 launch-switch rules: %d checks PASS (--host-rules kept: known, shell-closed)\n", checks);
  return 0;
}
"""


def compile_and_run(source, include, label):
    with tempfile.TemporaryDirectory(prefix="rearc-launch-switches-") as temp:
        cc, exe = Path(temp) / "test.cc", Path(temp) / "test"
        cc.write_text(source)
        subprocess.run(["xcrun", "clang++", "-std=c++20", "-Wall", "-Werror", f"-I{include}", str(cc), "-o", str(exe)],
                       check=True)
        result = subprocess.run([str(exe)], capture_output=True, text=True)
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
        assert result.returncode == 0, f"{label}: {result.returncode}"


def main():
    compile_and_run(TEST_159, HEADER_DIR, "159")
    mm = SRC_156 / "chrome/browser/rearc_bridge/rearc_engine_abi.mm"
    if not mm.exists():
        print(f"156 launch-switch rules: not checked ({mm} absent)")
        return
    text = mm.read_text()
    function = re.search(r"^enum class LaunchSwitch \{.*?^\}\n", text, re.S | re.M)
    assert function, "156: ClassifyLaunchSwitch not found"
    # The drop rule in ReArcEngineRun's loop: kNever always, kTest without the allow.
    assert re.search(r"kind == rearc::LaunchSwitch::kNever \|\|\s*\(kind == rearc::LaunchSwitch::kTest && "
                     r"!a\.allow_test_switches\)", text), "156: the drop rule changed"
    print("156 drop rule: kNever always, kTest without ReArcEngineAllowTestSwitches (read from ReArcEngineRun) PASS")
    compile_and_run(TEST_156.replace("@@FUNCTION@@", function.group(0)), HEADER_DIR, "156")


if __name__ == "__main__":
    main()
