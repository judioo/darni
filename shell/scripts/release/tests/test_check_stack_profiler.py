"""check-stack-profiler.py: what it reads from the process list, and the switch it reads from the shell."""
import importlib.util
from pathlib import Path
import unittest

SCRIPTS = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("check_stack_profiler", SCRIPTS / "check-stack-profiler.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

APP = "/x/Chromium.app/Contents/MacOS/Chromium"
GPU = "/x/Helper --type=gpu-process --a=b"
NETWORK = "/x/Helper --type=utility --utility-sub-type=network.mojom.NetworkService --lang=en"
LISTING = f"""  10     1 {APP} --headless=new
  11    10 {GPU} --start-stack-profiler
  12    10 {NETWORK}
  13    10 /x/Helper --type=renderer --start-stack-profiler
  14    99 {GPU}
"""


class ReadTests(unittest.TestCase):
    def test_only_the_engines_own_children_count(self):
        commands = check.children(LISTING, 10)
        self.assertEqual(len(commands), 3)
        self.assertEqual(check.sampled(commands), {"gpu-process": True, "network.mojom.NetworkService": False})

    def test_a_process_not_started_yet_is_missing_not_clean(self):
        self.assertEqual(check.sampled([GPU]), {"gpu-process": False})

    def test_the_test_mode_of_the_switch_counts_too(self):
        self.assertEqual(check.sampled([GPU + " --start-stack-profiler=browser-test"]), {"gpu-process": True})

    def test_the_shell_passes_the_switch(self):
        self.assertIn(check.SWITCH, check.engine_probe.every_launch_switches())

    def test_thread_names_are_read_from_a_sample(self):
        report = "    812 Thread_77   DispatchQueue_1: com.apple.main-thread  (serial)\n    812 Thread_78: HangWatcher\n"
        self.assertEqual(check.threads(report), {"HangWatcher"})


if __name__ == "__main__":
    unittest.main()
