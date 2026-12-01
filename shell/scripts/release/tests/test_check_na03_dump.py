"""check-na03-dump.py, the NA-03 matcher release.sh's one teardown retry relies on (security
RC-159-OPEN-CONDITIONS, 12-01): a matching dump, dumps that don't match, and a dump that won't
read or symbolize (fail closed). The listings are the 12-01 RC launch check's dump as symbolized,
addresses removed. Comes out with tab/119, with the matcher."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "check-na03-dump.py"
spec = importlib.util.spec_from_file_location("check_na03_dump", SCRIPT)
na03 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(na03)

MAIN = ["libsystem_kernel.dylib: 0x0",
        "Chromium_Framework: base::WaitableEvent::Wait(base::Location const&)",
        "Chromium_Framework: base::internal::TaskTracker::CompleteShutdown()",
        "Chromium_Framework: content::BrowserMainLoop::ShutdownThreadsAndCleanUp()",
        "Chromium_Framework: content::BrowserMainRunnerImpl::Shutdown()",
        "Chromium_Framework: content::BrowserMain(content::MainFunctionParams)",
        "Chromium_Framework: ChromeMain",
        "Chromium_Framework: ReArcEngineRun",
        "ReArc: ChromiumRuntime.run(arguments:keychain:testSwitches:)",
        "ReArc: static ChromiumHost.launch(_:)",
        "ReArc: main"]
METRICS = ["libobjcMsgSend.dylib: 0x0", "LaunchServices: 0x0", "AppKit: 0x0",
           "Chromium_Framework: shell_integration::GetDefaultBrowser()",
           "Chromium_Framework: (anonymous namespace)::RecordStartupMetrics()",
           "Chromium_Framework: base::TaskAnnotator::RunTaskImpl(base::PendingTask&)",
           "Chromium_Framework: base::internal::TaskTracker::RunSkipOnShutdown(base::internal::Task&)",
           "Chromium_Framework: base::internal::WorkerThread::RunWorker()"]
TCC = ["TCC: 0x0",
       "Chromium_Framework: system_permission_settings::CheckSystemMediaCapturePermission(NSString*)",
       "Chromium_Framework: base::internal::TaskTracker::RunContinueOnShutdown(base::internal::Task&)",
       "Chromium_Framework: base::internal::WorkerThread::RunWorker()"]
IDLE = ["libsystem_kernel.dylib: 0x0", "Chromium_Framework: base::internal::WorkerThread::Delegate::WaitForWork()"]


def listing(main=MAIN, workers=(METRICS, TCC, IDLE)):
    return [("CrBrowserMain", list(main))] + [("ThreadPoolBackgroundWorker", list(w)) for w in workers]


class MatcherTests(unittest.TestCase):
    def test_the_na03_dump_matches(self):
        ok, reason = na03.match(listing())
        self.assertTrue(ok, reason)

    def test_another_shutdown_blocking_task_does_not_match(self):
        other = [f.replace("RecordStartupMetrics", "WriteHistoryIndex") for f in METRICS]
        ok, reason = na03.match(listing(workers=(other, TCC)))
        self.assertFalse(ok)
        self.assertIn("not RecordStartupMetrics", reason)

    def test_a_second_shutdown_blocking_task_does_not_match(self):
        second = ["Chromium_Framework: SomethingElse()",
                  "Chromium_Framework: base::internal::TaskTracker::RunBlockShutdown(base::internal::Task&)"]
        ok, reason = na03.match(listing(workers=(METRICS, second)))
        self.assertFalse(ok)
        self.assertIn("2 threads", reason)

    def test_a_shell_frame_above_the_engine_entry_does_not_match(self):
        main = MAIN[:3] + ["ReArc: BrowserViewModel.applicationShouldTerminate(_:)"] + MAIN[3:]
        ok, reason = na03.match(listing(main=main))
        self.assertFalse(ok)
        self.assertIn("shell frame", reason)

    def test_a_main_thread_elsewhere_does_not_match(self):
        main = [f for f in MAIN if "CompleteShutdown" not in f]
        self.assertFalse(na03.match(listing(main=main))[0])
        self.assertFalse(na03.match([("ThreadPoolBackgroundWorker", METRICS)])[0], "no CrBrowserMain")

    def test_matching_is_by_names_from_a_listing_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "listing.txt"
            path.write_text("".join(f"thread {n}\n" + "".join(f"  {f}\n" for f in fr) for n, fr in listing()))
            run = subprocess.run([sys.executable, "-I", str(SCRIPT), "--listing", str(path)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stdout)
            self.assertIn("MATCH", run.stdout)

    def test_a_dump_that_wont_read_or_symbolize_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "bad.dmp"
            bad.write_bytes(b"not a minidump")
            run = subprocess.run([sys.executable, "-I", str(SCRIPT), "--dsym", str(Path(tmp) / "missing.dSYM"),
                                  "--app", str(Path(tmp) / "Missing.app"), str(bad)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 2, run.stdout)
            self.assertIn("NO MATCH", run.stdout)
            run = subprocess.run([sys.executable, "-I", str(SCRIPT), str(bad)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 2, "no dSYM given")


if __name__ == "__main__":
    unittest.main()
