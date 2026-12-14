"""heavy-job.sh on a lock in a temporary directory (DARNI_HEAVY_JOB_LOCK): the real lock in
~/Library/Caches is never touched. The jobs are `sh` one-liners; nothing heavy runs."""
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
import time
import unittest

HEAVY_JOB = Path(__file__).resolve().parents[2] / "heavy-job.sh"
# The script as it was before the queue (main at 3ee574ea7): other checkouts run it until they
# have this change, on the same lock.
BEFORE_THE_QUEUE = "3ee574ea714f8c5fa88a1d8d610964249d8373d3"


def started(pid):
    """What heavy-job.sh records beside a pid: when that process started."""
    return subprocess.run(["ps", "-o", "lstart=", "-p", str(pid)], capture_output=True, text=True,
                          env={**os.environ, "LC_ALL": "C"}).stdout.strip()


class HeavyJobCase(unittest.TestCase):
    script = HEAVY_JOB

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="darni-heavy-job-")
        self.addCleanup(self.temp.cleanup)
        self.dir = Path(self.temp.name)
        self.lock = self.dir / "heavy.lock"
        self.queue = self.dir / "heavy.lock.queue"
        self.env = {**os.environ, "DARNI_HEAVY_JOB_LOCK": str(self.lock), "DARNI_HEAVY_JOB_POLL": "0.05"}
        self.env.pop("DARNI_HEAVY_JOB_HELD", None)
        self.processes = []
        self.addCleanup(self.stop_processes)

    def stop_processes(self):
        # SIGTERM first: heavy-job.sh passes it on, so no command is left behind holding a pipe.
        for process in self.processes:
            if process.poll() is None:
                try:
                    process.send_signal(signal.SIGCONT)   # a stopped one cannot take SIGTERM
                    process.terminate()
                except ProcessLookupError:
                    pass
        for process in self.processes:
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            for pipe in (process.stdout, process.stderr):
                if pipe:
                    pipe.close()
        owner = self.lock / "owner"
        if owner.exists():  # a hold's keeper outlives the command that made it
            for line in owner.read_text().splitlines():
                if line.startswith("pid=") and "kind=hold" in owner.read_text():
                    try:
                        os.kill(int(line[4:]), signal.SIGKILL)
                    except (ProcessLookupError, ValueError):
                        pass

    def heavy(self, *arguments, timeout=20, script=None, **env):
        return subprocess.run([str(script or self.script), *arguments], capture_output=True, text=True, timeout=timeout,
                              env={**self.env, **env})

    def start(self, *arguments, script=None, **env):
        process = subprocess.Popen([str(script or self.script), *arguments], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True, env={**self.env, **env})
        self.processes.append(process)
        return process

    def status(self):
        return self.heavy("--status").stdout.strip()

    # The queue beside the lock

    def tickets(self):
        """The tickets as {field: value}, in the order of their turns."""
        found = []
        for path in sorted(self.queue.glob("q.*")):
            try:
                found.append(dict(line.split("=", 1) for line in path.read_text().splitlines()) | {"path": path})
            except OSError:
                pass   # given back since the list was made
        return found

    def waiting(self):
        return [ticket["name"] for ticket in self.tickets()]

    def queued(self, name, *arguments, **env):
        """Starts a job that has to wait; returns once its ticket is in the queue."""
        process = self.start(*(arguments or (name, "--", "sh", "-c", f'echo {name} >> "$0"', str(self.dir / "order.txt"))), **env)
        self.wait_for(lambda: any(ticket["pid"] == str(process.pid) for ticket in self.tickets()), f"{name}'s ticket")
        return process

    def ticket(self, number, pid, name, pstart=None, kind="run"):
        """A ticket written by hand, as the script writes one."""
        self.queue.mkdir(exist_ok=True)
        path = self.queue / f"q.{0 if kind == 'hold' else 1}.{number:010d}"
        path.write_text(f"pid={pid}\npstart={started(pid) if pstart is None else pstart}\nname={name}\nkind={kind}\n"
                        "since=2026-11-01 10:00:00\npoll=1\n")
        (self.queue / f"beat.{path.name}").write_text("0\n")
        return path

    def wait_for(self, condition, what, seconds=10):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(0.02)
        self.fail(f"timed out waiting for {what}")

    def hold_open(self, name="first"):
        """A job that holds the lock until the file `go` appears."""
        go = self.dir / f"go-{name}"
        process = self.start(name, "--", "sh", "-c", f'echo {name} >> "$0"; while [ ! -e "$1" ]; do sleep 0.05; done; echo {name}-end >> "$0"',
                             str(self.dir / "order.txt"), str(go))
        self.wait_for(lambda: self.status().startswith(f"held by {name} "), f"{name} to take the lock")
        return process, go

    def order(self):
        path = self.dir / "order.txt"
        return path.read_text().split() if path.exists() else []

    def stale_lock(self, pid, name="gone", pstart=None, kind="run"):
        self.lock.mkdir()
        lines = [f"pid={pid}", f"name={name}", f"kind={kind}", "started=2026-11-01 10:00:00", "until=", "token=old", "command=swift test"]
        if pstart is not None:
            lines.insert(1, f"pstart={pstart}")
        (self.lock / "owner").write_text("\n".join(lines) + "\n")

    def dead_pid(self):
        process = subprocess.Popen(["true"])
        process.wait()
        return process.pid


class HeavyJobTests(HeavyJobCase):
    # Running a command

    def test_the_command_runs_with_the_lock_and_frees_it(self):
        result = self.heavy("build", "--", "sh", "-c", 'cat "$DARNI_HEAVY_JOB_LOCK/owner"; echo "held=$DARNI_HEAVY_JOB_HELD"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("name=build\n", result.stdout)
        self.assertIn("kind=run\n", result.stdout)
        self.assertRegex(result.stdout, r"pid=\d+\n")
        self.assertRegex(result.stdout, r"started=\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\n")
        self.assertIn("command=sh -c cat", result.stdout)
        self.assertIn("held=build", result.stdout)
        self.assertFalse(self.lock.exists())
        self.assertEqual(self.status(), "free")

    def test_the_commands_exit_status_and_input_pass_through(self):
        self.assertEqual(self.heavy("build", "--", "sh", "-c", "exit 7").returncode, 7)
        result = subprocess.run([str(HEAVY_JOB), "build", "--", "cat"], input="from stdin\n", capture_output=True, text=True, env=self.env)
        self.assertEqual(result.stdout, "from stdin\n")
        self.assertFalse(self.lock.exists())

    def test_two_contenders_run_one_after_the_other(self):
        first, go = self.hold_open("first")
        second = self.start("second", "--", "sh", "-c", 'echo second >> "$0"', str(self.dir / "order.txt"), DARNI_HEAVY_JOB_REPORT="1")
        time.sleep(2.5)   # two report lines; 1.3 s was too short for the second at load 100
        self.assertIsNone(second.poll(), "the second job waits")
        self.assertEqual(self.order(), ["first"])
        go.touch()
        self.assertEqual(first.wait(timeout=10), 0)
        self.assertEqual(second.wait(timeout=10), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second"])
        waiting = [line for line in second.stderr.read().splitlines() if "second is waiting for first (pid" in line]
        self.assertGreaterEqual(len(waiting), 2, "the holder is printed at once and then at every report interval")
        self.assertIn("sh -c echo first", waiting[0])
        self.assertEqual(self.status(), "free")

    def test_status_names_the_holder(self):
        first, go = self.hold_open("first")
        self.assertRegex(self.status(), rf"^held by first \(pid {first.pid}\) since \d{{4}}-\d\d-\d\d \d\d:\d\d:\d\d: sh -c ")
        go.touch()
        first.wait(timeout=10)
        self.assertEqual(self.status(), "free")

    # Not waiting

    def test_try_exits_75_when_the_lock_is_taken(self):
        first, go = self.hold_open("first")
        result = self.heavy("--try", "second", "--", "sh", "-c", 'echo second >> "$0"', str(self.dir / "order.txt"))
        self.assertEqual(result.returncode, 75)
        self.assertIn("taken by first (pid", result.stderr)
        self.assertEqual(self.order(), ["first"], "the command did not run")
        self.assertTrue(self.status().startswith("held by first "), "the holder keeps the lock")
        go.touch()
        first.wait(timeout=10)

    def test_try_runs_when_the_lock_is_free(self):
        self.assertEqual(self.heavy("--try", "second", "--", "true").returncode, 0)

    def test_timeout_gives_up_with_75(self):
        first, go = self.hold_open("first")
        began = time.monotonic()
        result = self.heavy("--timeout", "1", "second", "--", "sh", "-c", 'echo second >> "$0"', str(self.dir / "order.txt"))
        self.assertEqual(result.returncode, 75)
        self.assertGreaterEqual(time.monotonic() - began, 0.9)
        self.assertIn("after 1s; giving up (--timeout)", result.stderr)
        self.assertEqual(self.order(), ["first"])
        go.touch()
        first.wait(timeout=10)

    def test_timeout_is_not_reached_when_the_lock_frees_in_time(self):
        first, go = self.hold_open("first")
        second = self.start("--timeout", "15", "second", "--", "sh", "-c", 'echo second >> "$0"', str(self.dir / "order.txt"))
        time.sleep(0.3)
        go.touch()
        self.assertEqual(second.wait(timeout=10), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second"])

    # Stale locks

    def test_a_lock_whose_pid_is_dead_is_taken_over_with_a_note(self):
        pid = self.dead_pid()
        self.stale_lock(pid, name="gone")
        self.assertIn("free (a stale lock is left: gone", self.status())
        result = self.heavy("next", "--", "sh", "-c", 'cat "$DARNI_HEAVY_JOB_LOCK/owner"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"took over a stale lock: gone (pid {pid}, since 2026-11-01 10:00:00) is gone", result.stderr)
        self.assertIn("name=next\n", result.stdout)
        self.assertFalse(self.lock.exists())

    def test_a_pid_reused_by_another_process_is_stale_too(self):
        self.stale_lock(os.getpid(), pstart="Thu Jan  1 00:00:00 1970")
        result = self.heavy("--try", "next", "--", "true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("took over a stale lock", result.stderr)

    def test_a_lock_whose_pid_is_alive_is_not_taken_over(self):
        self.stale_lock(os.getpid(), name="alive", pstart=started(os.getpid()))
        result = self.heavy("--try", "next", "--", "true")
        self.assertEqual(result.returncode, 75)
        self.assertTrue((self.lock / "owner").read_text().startswith(f"pid={os.getpid()}\n"))

    def test_a_lock_without_an_owner_is_busy_at_first_and_stale_after_ten_seconds(self):
        self.lock.mkdir()
        self.assertEqual(self.heavy("--try", "next", "--", "true").returncode, 75, "it may be mid-take")
        old = time.time() - 60
        os.utime(self.lock, (old, old))
        result = self.heavy("--try", "next", "--", "true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("took over a stale lock that named no owner", result.stderr)

    def test_two_waiters_on_a_stale_lock_do_not_both_take_it(self):
        self.stale_lock(self.dead_pid())
        log = self.dir / "overlap.txt"
        job = 'echo start >> "$0"; sleep 0.3; echo end >> "$0"'
        contenders = [self.start(f"job{n}", "--", "sh", "-c", job, str(log)) for n in range(4)]
        for contender in contenders:
            self.assertEqual(contender.wait(timeout=20), 0)
        self.assertEqual(log.read_text().split(), ["start", "end"] * 4, "no two ran at once")

    def silent_ps(self):
        """A PATH whose ps answers nothing, as ps can for a live process under heavy load."""
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        fake = bin_dir / "ps"
        fake.write_text("#!/bin/sh\nexit 0\n")
        fake.chmod(0o755)
        return f"{bin_dir}:{os.environ['PATH']}"

    def test_a_live_holder_that_ps_does_not_answer_for_keeps_the_lock(self):
        # The holder is alive (this test's own pid); only ps is silent. It must not look stale.
        self.stale_lock(os.getpid(), name="busy", pstart=started(os.getpid()))
        result = self.heavy("--try", "second", "--", "true", PATH=self.silent_ps())
        self.assertEqual(result.returncode, 75, result.stderr)
        self.assertIn("name=busy\n", (self.lock / "owner").read_text())

    def test_a_dead_holder_is_still_taken_over_when_ps_is_silent(self):
        self.stale_lock(self.dead_pid())
        result = self.heavy("--try", "second", "--", "true", PATH=self.silent_ps())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("took over a stale lock", result.stderr)

    # Nesting

    def test_inside_a_heavy_job_the_command_runs_directly(self):
        self.stale_lock(os.getpid(), name="outer", pstart=started(os.getpid()))  # taken, and never freed here
        result = self.heavy("inner", "--", "sh", "-c", "echo ran as $DARNI_HEAVY_JOB_HELD", DARNI_HEAVY_JOB_HELD="outer")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "ran as outer\n")
        self.assertIn("name=outer\n", (self.lock / "owner").read_text(), "the outer job's lock is untouched")

    def test_a_job_that_calls_another_job_does_not_deadlock(self):
        result = self.heavy("outer", "--", str(HEAVY_JOB), "inner", "--", "sh", "-c", 'sed -n "s/^name=//p" "$DARNI_HEAVY_JOB_LOCK/owner"', timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "outer\n")
        self.assertEqual(self.status(), "free")

    # Signals

    def test_sigterm_stops_the_command_and_frees_the_lock(self):
        pid_file = self.dir / "child.pid"
        job = self.start("build", "--", "sh", "-c", 'echo $$ > "$0"; exec sleep 60', str(pid_file))
        self.wait_for(pid_file.exists, "the command to start")
        self.wait_for(lambda: pid_file.read_text().strip() != "", "the command's pid")
        child = int(pid_file.read_text())
        self.assertTrue(self.status().startswith("held by build "))
        job.send_signal(signal.SIGTERM)
        self.assertEqual(job.wait(timeout=10), 128 + signal.SIGTERM)
        self.assertEqual(self.status(), "free")
        self.assertFalse(self.lock.exists())
        self.wait_for(lambda: started(child) == "", "the command to be gone")

    def test_a_killed_holder_leaves_a_lock_the_next_job_takes_over(self):
        pid_file = self.dir / "child.pid"
        job = self.start("build", "--", "sh", "-c", 'echo $$ > "$0"; exec sleep 60', str(pid_file))
        self.wait_for(lambda: pid_file.exists() and pid_file.read_text().strip() != "", "the command to start")
        job.kill()
        job.wait(timeout=10)
        os.kill(int(pid_file.read_text()), signal.SIGKILL)
        result = self.heavy("next", "--", "true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("took over a stale lock: build", result.stderr)

    # Holds

    def test_hold_keeps_the_lock_until_released_by_the_same_name(self):
        result = self.heavy("--hold", "perf", "60")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("perf holds the lock until", result.stdout)
        self.assertRegex(self.status(), r"^held by perf \(a hold, pid \d+\) since .*, until \d{4}-")
        self.assertEqual(self.heavy("--try", "build", "--", "true").returncode, 75)
        refused = self.heavy("--release", "build")
        self.assertEqual(refused.returncode, 1)
        self.assertIn("only --release perf ends it", refused.stderr)
        self.assertTrue(self.status().startswith("held by perf "), "another name cannot release it")
        released = self.heavy("--release", "perf")
        self.assertEqual(released.returncode, 0, released.stderr)
        self.assertEqual(released.stdout, "released perf\n")
        self.assertEqual(self.status(), "free")
        self.assertEqual(self.heavy("--try", "build", "--", "true").returncode, 0)

    def test_hold_ends_when_its_time_runs_out(self):
        # Two seconds: at load 100 the status call after a hold of one came too late, once.
        self.assertEqual(self.heavy("--hold", "perf", "2").returncode, 0)
        self.assertTrue(self.status().startswith("held by perf "))
        self.wait_for(lambda: self.status() == "free", "the hold to run out", seconds=8)

    def test_a_holds_time_counts_from_when_it_gets_the_lock(self):
        # On 12-06 the release holds waited 10 to 40 minutes for the lock, which the window lost.
        first, go = self.hold_open("first")
        asked = int(time.time())
        hold = self.queued("release", "--hold", "release", "3")
        time.sleep(3.5)   # longer than the whole window
        self.assertIsNone(hold.poll())
        freed = int(time.time())
        go.touch()
        self.assertEqual(hold.wait(timeout=20), 0)
        until = int([line for line in (self.lock / "owner").read_text().splitlines() if line.startswith("until=")][0][6:])
        self.assertGreaterEqual(until, freed + 3, "three seconds from the moment it had the lock")
        self.assertGreaterEqual(until, asked + 6, "not three seconds from when it was asked for")
        self.assertIn(time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(until)), hold.stdout.read(), "the end it prints is that one")
        time.sleep(1)
        self.assertTrue(self.status().startswith("held by release (a hold"), "a second later the window is still open")
        result = self.heavy("release", "--", "sh", "-c", "echo inside $DARNI_HEAVY_JOB_HELD", timeout=10)
        self.assertEqual((result.returncode, result.stdout), (0, "inside release\n"), result.stderr)
        self.wait_for(lambda: self.status() == "free", "the hold to run out by itself", seconds=10)

    def test_a_hold_that_takes_over_a_stale_lock_counts_from_then_too(self):
        self.stale_lock(self.dead_pid())
        before = int(time.time())
        result = self.heavy("--hold", "perf", "60")
        self.assertEqual(result.returncode, 0, result.stderr)
        until = int([line for line in (self.lock / "owner").read_text().splitlines() if line.startswith("until=")][0][6:])
        self.assertGreaterEqual(until, before + 60)
        self.assertLessEqual(until, int(time.time()) + 60)
        self.heavy("--release", "perf")

    def test_hold_waits_for_a_running_job_and_try_does_not(self):
        first, go = self.hold_open("first")
        self.assertEqual(self.heavy("--try", "--hold", "perf", "60").returncode, 75)
        self.assertEqual(self.heavy("--timeout", "0", "--hold", "perf", "60").returncode, 75)
        waiting = self.start("--hold", "perf", "60")
        time.sleep(0.3)
        self.assertIsNone(waiting.poll())
        go.touch()
        self.assertEqual(waiting.wait(timeout=10), 0)
        self.assertTrue(self.status().startswith("held by perf (a hold"))
        self.heavy("--release", "perf")

    def test_a_hold_from_inside_a_heavy_job_is_refused(self):
        result = self.heavy("outer", "--", str(HEAVY_JOB), "--hold", "perf", "60")
        self.assertEqual(result.returncode, 64)
        self.assertIn("cannot be taken from inside the heavy job outer", result.stderr)
        self.assertEqual(self.status(), "free")

    def test_a_command_of_the_same_name_runs_inside_the_hold(self):
        self.heavy("--hold", "perf", "60")
        result = self.heavy("perf", "--", "sh", "-c", "echo measured as $DARNI_HEAVY_JOB_HELD", timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "measured as perf\n")
        self.assertTrue(self.status().startswith("held by perf (a hold"), "the hold outlives the command")
        self.assertEqual(list(self.lock.glob("join.*")), [])
        self.heavy("--release", "perf")

    def test_a_hold_does_not_end_while_a_command_inside_it_runs(self):
        # At load 100 a hold of one second ended before the command had started.
        self.heavy("--hold", "perf", "3")
        inside = self.start("perf", "--", "sleep", "6")
        self.wait_for(lambda: list(self.lock.glob("join.*")), "the command to join the hold", seconds=3)
        time.sleep(4.2)
        self.assertIsNone(inside.poll())
        self.assertTrue(self.status().startswith("held by perf (a hold"), "past its time, kept for the running command")
        self.assertEqual(self.heavy("--try", "build", "--", "true").returncode, 75)
        self.assertEqual(inside.wait(timeout=10), 0)
        self.wait_for(lambda: self.status() == "free", "the hold to end after the command", seconds=6)

    def test_release_refuses_a_running_job_and_says_free_when_free(self):
        self.assertEqual(self.heavy("--release", "perf").stdout, "free\n")
        first, go = self.hold_open("perf")
        refused = self.heavy("--release", "perf")
        self.assertEqual(refused.returncode, 1)
        self.assertIn("a running job", refused.stderr)
        self.assertTrue(self.status().startswith("held by perf (pid"))
        go.touch()
        first.wait(timeout=10)

    def test_a_hold_whose_keeper_died_is_stale(self):
        self.heavy("--hold", "perf", "60")
        keeper = int([line for line in (self.lock / "owner").read_text().splitlines() if line.startswith("pid=")][0][4:])
        os.kill(keeper, signal.SIGKILL)
        self.wait_for(lambda: started(keeper) == "", "the keeper to be gone")
        result = self.heavy("--try", "build", "--", "true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("took over a stale lock: perf", result.stderr)

    # The queue: the jobs that wait get the lock in the order they came

    def test_three_waiters_get_the_lock_in_the_order_they_came(self):
        first, go = self.hold_open("first")
        # The later a job comes, the faster it tries: without the queue the last would win.
        waiters = [self.queued("second", DARNI_HEAVY_JOB_POLL="0.4"), self.queued("third", DARNI_HEAVY_JOB_POLL="0.2"),
                   self.queued("fourth", DARNI_HEAVY_JOB_POLL="0.01")]
        self.assertEqual(self.waiting(), ["second", "third", "fourth"])
        time.sleep(0.5)
        self.assertEqual(self.order(), ["first"])
        go.touch()
        for process in [first, *waiters]:
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second", "third", "fourth"])
        self.assertEqual(self.tickets(), [], "every ticket was given back")
        self.assertEqual(self.status(), "free")

    def test_a_job_that_frees_the_lock_and_asks_again_goes_to_the_back(self):
        # A chain of three runs, each asking for the lock the moment the one before it ends, and
        # trying forty times as often as the two jobs that came while its first run had the lock.
        order, go = self.dir / "order.txt", self.dir / "go"
        chain = self.dir / "chain.sh"
        chain.write_text(f'#!/bin/bash\nfor run in 1 2 3; do\n  "{self.script}" chain -- sh -c \'echo chain >> "$0"; '
                         f'while [ ! -e "$1" ]; do sleep 0.02; done\' "{order}" "{go}" || exit 1\ndone\n')
        chain.chmod(0o755)
        chained = subprocess.Popen([str(chain)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                   env={**self.env, "DARNI_HEAVY_JOB_POLL": "0.01"})
        self.processes.append(chained)
        self.wait_for(lambda: self.status().startswith("held by chain "), "the chain's first run")
        others = [self.queued("mac-tests", DARNI_HEAVY_JOB_POLL="0.4"), self.queued("release", DARNI_HEAVY_JOB_POLL="0.4")]
        go.touch()
        self.assertEqual(chained.wait(timeout=30), 0, chained.stderr.read())
        for process in others:
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["chain", "mac-tests", "release", "chain", "chain"])
        self.assertEqual(self.tickets(), [])

    def test_many_jobs_that_come_at_once_each_get_their_own_ticket_and_one_turn(self):
        first, go = self.hold_open("first")
        log = self.dir / "overlap.txt"
        jobs = [self.start(f"job{number}", "--", "sh", "-c", 'echo start-$1 >> "$0"; sleep 0.1; echo end-$1 >> "$0"', str(log), str(number))
                for number in range(10)]
        self.wait_for(lambda: len(self.tickets()) == 10, "ten tickets")
        self.assertEqual(sorted(ticket["pid"] for ticket in self.tickets()), sorted(str(job.pid) for job in jobs))
        queued = [ticket["name"] for ticket in self.tickets()]
        go.touch()
        for job in jobs:
            self.assertEqual(job.wait(timeout=60), 0)
        ran = log.read_text().split()
        self.assertEqual(ran, [f"{edge}-{name[3:]}" for name in queued for edge in ("start", "end")],
                         "one at a time, in the order of the tickets")
        self.assertEqual(list(self.queue.iterdir()), [])

    def test_a_dead_waiters_ticket_is_skipped(self):
        first, go = self.hold_open("first")
        doomed = self.queued("doomed")
        second = self.queued("second")
        doomed.kill()   # no chance to give its ticket back
        doomed.wait(timeout=10)
        self.assertEqual(self.waiting(), ["doomed", "second"], "the ticket is left behind")
        go.touch()
        self.assertEqual(second.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second"])
        self.assertEqual(self.tickets(), [], "and removed by the job behind it")
        self.assertEqual(list(self.queue.iterdir()), [])

    def test_tickets_of_a_dead_pid_and_of_a_reused_pid_are_removed(self):
        self.ticket(1, self.dead_pid(), "gone")
        self.ticket(2, os.getpid(), "reused", pstart="Thu Jan  1 00:00:00 1970")
        self.assertEqual(self.status(), "free", "neither is shown as waiting")
        result = self.heavy("--try", "next", "--", "true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.tickets(), [])

    def test_a_waiter_that_is_stopped_gives_its_ticket_back(self):
        first, go = self.hold_open("first")
        second = self.queued("second")
        second.send_signal(signal.SIGTERM)
        self.assertNotEqual(second.wait(timeout=10), 0)
        # bash 3.2 can run the exit trap in a child it has just forked and not in the script's
        # own process, so the ticket can go a moment after the script has (seen at load 160).
        self.wait_for(lambda: list(self.queue.iterdir()) == [], "the stopped waiter's ticket to go", seconds=5)
        self.assertEqual(self.order(), ["first"], "its command never ran")
        # At any moment of taking the ticket too, before it is named or the file it is made
        # from is removed.
        for delay in range(12):
            early = self.start("early", "--", "true")
            time.sleep(0.004 * delay)
            early.send_signal(signal.SIGTERM)
            early.wait(timeout=10)
            self.wait_for(lambda: list(self.queue.iterdir()) == [], f"the ticket of a waiter stopped {4 * delay} ms after its start",
                          seconds=5)
        go.touch()
        first.wait(timeout=10)

    def test_try_and_timeout_give_the_ticket_back(self):
        first, go = self.hold_open("first")
        self.assertEqual(self.heavy("--try", "second", "--", "true").returncode, 75)
        self.assertEqual(self.heavy("--timeout", "0", "second", "--", "true").returncode, 75)
        self.assertEqual(self.heavy("--try", "--hold", "perf", "60").returncode, 75)
        self.assertEqual(self.tickets(), [])
        go.touch()
        first.wait(timeout=10)

    def test_try_does_not_jump_the_queue_when_the_lock_is_free(self):
        self.ticket(1, os.getpid(), "waiting")   # alive, and first: the lock is its to take
        result = self.heavy("--try", "next", "--", "sh", "-c", 'echo next >> "$0"', str(self.dir / "order.txt"))
        self.assertEqual(result.returncode, 75)
        self.assertIn(f"the lock is kept for waiting (pid {os.getpid()}), waiting since 2026-11-01 10:00:00, first in the queue; "
                      "not waiting (--try)", result.stderr)
        self.assertEqual(self.order(), [])
        self.assertEqual(self.waiting(), ["waiting"], "only its own ticket was given back")

    def test_a_stopped_waiter_is_passed_over_and_keeps_its_place(self):
        env = {"DARNI_HEAVY_JOB_ASLEEP": "2"}
        first, go = self.hold_open("first")
        sleepy = self.queued("sleepy", **env)
        second_go = self.dir / "go-second"
        second = self.queued("second", "second", "--", "sh", "-c", 'echo second >> "$0"; while [ ! -e "$1" ]; do sleep 0.05; done',
                             str(self.dir / "order.txt"), str(second_go), **env)
        sleepy.send_signal(signal.SIGSTOP)   # as a waiter was held back by hand on 12-06
        go.touch()
        self.wait_for(lambda: self.order() == ["first", "first-end", "second"], "second to pass the stopped job", seconds=20)
        self.assertIsNone(sleepy.poll())
        self.assertEqual(self.waiting(), ["sleepy"], "its ticket stays")
        self.assertRegex(self.heavy("--status", **env).stdout, r"  1\. sleepy \(pid \d+\), waiting since .* \(no sign of life for \d+s: "
                         r"passed over until it wakes\)\n")
        third = self.queued("third", **env)
        sleepy.send_signal(signal.SIGCONT)
        self.wait_for(lambda: "no sign of life" not in self.heavy("--status", **env).stdout, "the woken job's sign of life")
        second_go.touch()
        for process in (second, sleepy, third):
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second", "sleepy", "third"], "woken, it goes before the job behind it")

    def test_a_job_that_tries_slowly_is_not_taken_for_asleep(self):
        path = self.ticket(1, os.getpid(), "slow")
        path.write_text(path.read_text().replace("poll=1\n", "poll=60\n"))
        old = time.time() - 100   # past the 30 s, within what a 60 s poll is given
        os.utime(self.queue / f"beat.{path.name}", (old, old))
        self.assertEqual(self.heavy("--try", "next", "--", "true").returncode, 75)
        old = time.time() - 200
        os.utime(self.queue / f"beat.{path.name}", (old, old))
        self.assertEqual(self.heavy("--try", "next", "--", "true").returncode, 0)
        self.assertEqual(self.waiting(), ["slow"], "passed over, not removed")

    def test_status_lists_the_queue_in_order(self):
        first, go = self.hold_open("first")
        second, third = self.queued("second"), self.queued("third")
        hold = self.queued("perf", "--hold", "perf", "60")
        lines = self.heavy("--status").stdout.splitlines()
        self.assertRegex(lines[0], rf"^held by first \(pid {first.pid}\) since ")
        self.assertEqual(lines[1], "waiting, in this order:")
        self.assertRegex(lines[2], rf"^  1\. perf \(a hold, pid {hold.pid}\), waiting since \d{{4}}-\d\d-\d\d \d\d:\d\d:\d\d$")
        self.assertRegex(lines[3], rf"^  2\. second \(pid {second.pid}\), waiting since \d{{4}}-\d\d-\d\d \d\d:\d\d:\d\d$")
        self.assertRegex(lines[4], rf"^  3\. third \(pid {third.pid}\), waiting since ")
        self.assertEqual(len(lines), 5)
        go.touch()
        self.assertEqual(hold.wait(timeout=20), 0)
        self.heavy("--release", "perf")
        for process in (second, third):
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertEqual(self.heavy("--status").stdout, "free\n")

    def test_a_waiter_says_who_holds_the_lock_and_who_is_next(self):
        first, go = self.hold_open("first")
        second = self.queued("second")
        said = self.dir / "third.txt"
        with open(said, "w") as stderr:
            third = subprocess.Popen([str(self.script), "third", "--", "true"], stdout=subprocess.DEVNULL, stderr=stderr, env=self.env)
        self.processes.append(third)
        self.wait_for(lambda: "third is waiting" in said.read_text(), "third's first line")
        go.touch()
        for process in (second, third):
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertRegex(said.read_text(), rf"third is waiting for first \(pid {first.pid}\) since .*; "
                         rf"next in the queue is second \(pid {second.pid}\), waiting since ")
        self.assertNotIn("next in the queue", second.stderr.read())

    def test_a_job_runs_without_a_ticket_when_the_queue_cannot_be_made(self):
        self.queue.write_text("in the way\n")
        first, go = self.hold_open("first")
        second = self.start("second", "--", "sh", "-c", 'echo second >> "$0"', str(self.dir / "order.txt"))
        time.sleep(0.3)
        go.touch()
        self.assertEqual(second.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second"])

    # Holds and the queue: a hold has the next turn

    def test_a_hold_takes_the_next_turn_before_the_commands_that_wait(self):
        first, go = self.hold_open("first")
        second = self.queued("second")
        inside = self.queued("release")   # the job the window is for, already waiting
        third = self.queued("third")
        hold = self.queued("release", "--hold", "release", "60")
        self.assertEqual([(ticket["name"], ticket["kind"]) for ticket in self.tickets()],
                         [("release", "hold"), ("second", "run"), ("release", "run"), ("third", "run")])
        go.touch()
        self.assertEqual(hold.wait(timeout=20), 0, "the window opens as soon as the running job ends")
        self.assertEqual(inside.wait(timeout=20), 0, "and the waiting job of its name runs inside it")
        self.assertEqual(self.order(), ["first", "first-end", "release"])
        self.assertTrue(self.status().startswith("held by release (a hold"))
        self.assertEqual(self.waiting(), ["second", "third"])
        later = self.heavy("release", "--", "sh", "-c", 'echo release-again >> "$0"', str(self.dir / "order.txt"))
        self.assertEqual(later.returncode, 0, "a later job of its name runs inside it too, past the queue")
        self.assertEqual(self.heavy("--release", "release").returncode, 0)
        for process in (second, third):
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["first", "first-end", "release", "release-again", "second", "third"])
        self.assertEqual(self.tickets(), [])

    def test_holds_take_their_turns_in_the_order_they_were_asked_for(self):
        first, go = self.hold_open("first")
        perf = self.queued("perf", "--hold", "perf", "60", DARNI_HEAVY_JOB_POLL="0.4")
        release = self.queued("release", "--hold", "release", "60", DARNI_HEAVY_JOB_POLL="0.01")
        go.touch()
        self.assertEqual(perf.wait(timeout=20), 0)
        self.assertTrue(self.status().startswith("held by perf (a hold"))
        self.assertIsNone(release.poll())
        self.assertEqual(self.heavy("--release", "perf").returncode, 0)
        self.assertEqual(release.wait(timeout=20), 0)
        self.assertTrue(self.status().startswith("held by release (a hold"))
        self.heavy("--release", "release")

    # From a script that sources it

    def caller(self, body, **env):
        path = self.dir / "caller.sh"
        path.write_text(f'#!/usr/bin/env bash\nset -euo pipefail\nsource "{HEAVY_JOB}"\n{body}\n')
        path.chmod(0o755)
        return subprocess.run([str(path)], capture_output=True, text=True, timeout=20, env={**self.env, **env})

    def test_a_sourcing_script_holds_the_lock_between_begin_and_end(self):
        result = self.caller(f'''echo "before: $("{HEAVY_JOB}" --status)"
heavy_job_begin release
echo "pid: $$ $(sed -n 's/^pid=//p' "$DARNI_HEAVY_JOB_LOCK/owner")"
echo "inside: $("{HEAVY_JOB}" --status) held=$DARNI_HEAVY_JOB_HELD"
"{HEAVY_JOB}" inner -- echo "inner ran"
heavy_job_end
echo "after: $("{HEAVY_JOB}" --status) held=${{DARNI_HEAVY_JOB_HELD-unset}}"''')
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[0], "before: free")
        pid, owner = lines[1].split()[1:]
        self.assertEqual(pid, owner, "the script's own pid owns the lock")
        self.assertRegex(lines[2], r"^inside: held by release \(pid \d+\) since .* held=release$")
        self.assertEqual(lines[3], "inner ran")
        self.assertEqual(lines[4], "after: free held=unset")

    def test_a_sourcing_script_that_dies_frees_the_lock_at_exit(self):
        result = self.caller("heavy_job_begin release\nfalse\necho not reached")
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("not reached", result.stdout)
        self.assertFalse(self.lock.exists())

    def test_a_sourcing_scripts_own_exit_trap_is_kept(self):
        result = self.caller("trap 'echo mine' EXIT\nheavy_job_begin release\nheavy_job_end")
        self.assertEqual(result.stdout, "mine\n")
        self.assertFalse(self.lock.exists())

    def test_begin_inside_a_heavy_job_takes_nothing(self):
        self.stale_lock(os.getpid(), name="outer", pstart=started(os.getpid()))
        result = self.caller("heavy_job_begin release\necho ran\nheavy_job_end\necho held=$DARNI_HEAVY_JOB_HELD", DARNI_HEAVY_JOB_HELD="outer")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "ran\nheld=outer\n", "the outer job's mark stays")
        self.assertIn("name=outer\n", (self.lock / "owner").read_text())

    def test_begin_waits_for_the_holder(self):
        first, go = self.hold_open("first")
        path = self.dir / "waiter.sh"
        path.write_text(f'#!/usr/bin/env bash\nset -euo pipefail\nsource "{HEAVY_JOB}"\nheavy_job_begin second\necho second >> "{self.dir / "order.txt"}"\nheavy_job_end\n')
        path.chmod(0o755)
        waiter = subprocess.Popen([str(path)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=self.env)
        self.processes.append(waiter)
        time.sleep(0.3)
        self.assertIsNone(waiter.poll())
        go.touch()
        self.assertEqual(waiter.wait(timeout=10), 0)
        self.assertEqual(self.order(), ["first", "first-end", "second"])

    def test_begin_stands_in_the_queue_like_a_command(self):
        first, go = self.hold_open("first")
        second = self.queued("second", DARNI_HEAVY_JOB_POLL="0.4")
        path = self.dir / "waiter.sh"
        path.write_text(f'#!/usr/bin/env bash\nset -euo pipefail\nsource "{HEAVY_JOB}"\nheavy_job_begin third\n'
                        f'echo third >> "{self.dir / "order.txt"}"\nheavy_job_end\n')
        path.chmod(0o755)
        third = subprocess.Popen([str(path)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                 env={**self.env, "DARNI_HEAVY_JOB_POLL": "0.01"})
        self.processes.append(third)
        self.wait_for(lambda: self.waiting() == ["second", "third"], "the script's ticket")
        self.assertEqual(self.tickets()[1]["pid"], str(third.pid), "the ticket is the script's own pid's")
        go.touch()
        self.assertEqual(second.wait(timeout=20), 0)
        self.assertEqual(third.wait(timeout=20), 0, third.stderr.read())
        self.assertEqual(self.order(), ["first", "first-end", "second", "third"])
        self.assertEqual(self.tickets(), [])

    # Usage

    def test_wrong_usage_is_64_and_runs_nothing(self):
        for arguments in (["build"], ["--", "true"], ["build", "true"], ["--hold", "perf"], ["--hold", "perf", "soon"],
                          ["--timeout", "x", "build", "--", "true"], ["--frob"], ["bad name", "--", "true"], ["--release"]):
            result = self.heavy(*arguments)
            self.assertEqual(result.returncode, 64, arguments)
            self.assertFalse(self.lock.exists(), arguments)

    def test_help_prints_the_usage(self):
        result = self.heavy("--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn("Usage: scripts/heavy-job.sh", result.stdout)
        self.assertIn("Exit status:", result.stdout)
        self.assertIn("DARNI_HEAVY_JOB_ASLEEP", result.stdout)
        self.assertIn("count from the moment the hold", result.stdout)
        self.assertIn("opens a window with nothing in it", result.stdout)
        self.assertTrue(result.stdout.rstrip().endswith("70 no result, 75 --timeout."), "the whole comment, and no more")
        self.assertNotIn("_hj_lock", result.stdout)

    def test_the_default_lock_is_in_the_users_caches(self):
        text = HEAVY_JOB.read_text()
        self.assertIn('${DARNI_HEAVY_JOB_LOCK:-$HOME/Library/Caches/darni-heavy-job.lock}', text)

    def test_the_queue_is_beside_the_lock_and_not_in_it(self):
        # A job that frees the lock removes the lock directory, the older script's too.
        first, go = self.hold_open("first")
        second = self.queued("second")
        self.assertEqual([ticket["path"].parent for ticket in self.tickets()], [self.queue])
        self.assertEqual(sorted(path.name for path in self.lock.iterdir()), ["owner"])
        go.touch()
        self.assertEqual(second.wait(timeout=20), 0)


class HandOverRaceTests(HeavyJobCase):
    """A waiter that looks at the holder just as it frees the lock, and another job makes the lock
    again before it has written its owner file: the waiter must not take that fresh lock over as
    stale (both ran at once, test_old_and_new_jobs_together_never_run_two_at_once, 2026-12-07)."""

    def test_a_holder_that_frees_the_lock_while_it_is_looked_at_is_not_stale(self):
        self.stale_lock(os.getpid(), name="leaving", pstart=started(os.getpid()))
        path = self.dir / "racer.sh"
        path.write_text(f'''#!/usr/bin/env bash
source "{HEAVY_JOB}"
# The holder leaves between the look at its owner file and the check of its pid, and the next
# job makes the lock at once.
_hj_alive() {{ mv "$DARNI_HEAVY_JOB_LOCK" "$DARNI_HEAVY_JOB_LOCK.gone"; mkdir "$DARNI_HEAVY_JOB_LOCK"; return 1; }}
_hj_take racer run "" "true"
echo "take=$?"
''')
        path.chmod(0o755)
        result = subprocess.run([str(path)], capture_output=True, text=True, timeout=20, env=self.env)
        self.assertEqual(result.stdout, "take=1\n", result.stderr)
        self.assertEqual(list(self.lock.iterdir()), [], "no takeover and no owner file in the other job's fresh lock")
        self.assertNotIn("took over", result.stderr)

    def racer(self, body):
        path = self.dir / "racer.sh"
        path.write_text(f'''#!/usr/bin/env bash
source "{HEAVY_JOB}"
eval "$(declare -f _hj_own | sed '1s/_hj_own/_hj_own_real/')"
{body}
_hj_take racer run "" "true"
echo "take=$?"
''')
        path.chmod(0o755)
        return subprocess.run([str(path)], capture_output=True, text=True, timeout=20, env=self.env)

    def contender_owner(self, token):
        return f"pid={os.getpid()}\npstart={started(os.getpid())}\nname=old-waiter\nkind=run\nstarted=2026-12-14 10:00:00\nuntil=\ntoken={token}\ncommand=x\n"

    def test_a_fresh_lock_an_older_waiter_wrote_its_owner_into_first_is_left_to_it(self):
        owner = self.contender_owner("theirs")
        result = self.racer(f'''_hj_own() {{ printf '%s' '{owner}' > "$DARNI_HEAVY_JOB_LOCK/owner"; _hj_own_real "$@"; }}''')
        self.assertEqual(result.stdout, "take=1\n", result.stderr)
        self.assertIn("token=theirs\n", (self.lock / "owner").read_text(), "its owner file stays")

    def test_a_fresh_lock_an_older_waiter_takes_over_after_us_is_left_to_it(self):
        # The older waiter made its takeover folder before our owner file was there and writes its
        # own over ours a moment later: we wait for its takeover to end and see the lock is not ours.
        owner = self.contender_owner("theirs")
        result = self.racer(f'''_hj_own() {{
  mkdir "$DARNI_HEAVY_JOB_LOCK/takeover"
  _hj_own_real "$@" || return 1
  ( sleep 0.4; printf '%s' '{owner}' > "$DARNI_HEAVY_JOB_LOCK/owner.x"; mv -f "$DARNI_HEAVY_JOB_LOCK/owner.x" "$DARNI_HEAVY_JOB_LOCK/owner"; rmdir "$DARNI_HEAVY_JOB_LOCK/takeover" ) &
}}''')
        self.assertEqual(result.stdout, "take=1\n", result.stderr)
        self.assertIn("token=theirs\n", (self.lock / "owner").read_text())

    def test_a_fresh_lock_nobody_contends_is_ours(self):
        result = self.racer("")
        self.assertEqual(result.stdout, "take=0\n", result.stderr)
        self.assertIn("name=racer\n", (self.lock / "owner").read_text())
        self.assertEqual(sorted(path.name for path in self.lock.iterdir()), ["owner"], "no owner.new left")


class RecordsAndAwaitTests(HeavyJobCase):
    """The history beside the lock, the per-job .run and .done files, --detach, --await and the
    run times --status gives from the history."""

    def setUp(self):
        super().setUp()
        self.history = self.dir / "heavy.history.tsv"
        self.jobs = self.dir / "heavy.jobs"

    def rows(self):
        lines = self.history.read_text().splitlines() if self.history.exists() else []
        if lines:
            self.assertEqual(lines[0], "name\tkind\tstart\twait_s\trun_s\texit")
        return [dict(zip(("name", "kind", "start", "wait", "run", "exit"), line.split("\t"))) for line in lines[1:]]

    def done(self, name):
        found = sorted(self.jobs.glob(f"{name}.*.done"))
        return [path.read_text() for path in found]

    def detach(self, name, *command, **env):
        result = self.heavy("--detach", str(self.dir / f"{name}.log"), name, "--", *command, **env)
        self.assertEqual(result.returncode, 0, result.stderr)
        job = re.search(r"--await (\S+)$", result.stdout.strip()).group(1)
        process = int(re.search(r"\(pid (\d+)\)", result.stdout).group(1))
        self.addCleanup(kill_quietly, process)
        return job, process

    # The history

    def test_each_finished_job_is_one_line_of_the_history_beside_the_lock(self):
        self.assertEqual(self.heavy("build", "--", "sh", "-c", "sleep 1.1; exit 7").returncode, 7)
        self.assertEqual(self.heavy("test", "--", "true").returncode, 0)
        rows = self.rows()
        self.assertEqual([(row["name"], row["kind"], row["exit"]) for row in rows], [("build", "run", "7"), ("test", "run", "0")])
        self.assertRegex(rows[0]["start"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4}$")
        self.assertIn(rows[0]["wait"], ("0", "1"), "whole seconds: a free lock can still cross one")
        self.assertIn(rows[0]["run"], ("1", "2", "3"))
        self.assertFalse(self.lock.exists(), "nothing is left in the lock: the older script removes it whole")

    def test_the_history_counts_the_wait_apart_from_the_run(self):
        first, go = self.hold_open("first")
        second = self.queued("second")
        time.sleep(2.2)
        go.touch()
        self.assertEqual(second.wait(timeout=20), 0)
        row = [row for row in self.rows() if row["name"] == "second"][0]
        self.assertGreaterEqual(int(row["wait"]), 2)
        self.assertLessEqual(int(row["run"]), 1)

    def test_a_job_that_did_not_get_the_lock_is_not_in_the_history(self):
        first, go = self.hold_open("first")
        self.assertEqual(self.heavy("--try", "second", "--", "true").returncode, 75)
        self.assertEqual(self.done("second"), ["75\n"], "but its .done file says it gave up")
        go.touch()
        first.wait(timeout=10)
        self.assertEqual([row["name"] for row in self.rows()], ["first"])

    def test_a_job_inside_a_hold_and_the_hold_itself_are_in_the_history(self):
        self.assertEqual(self.heavy("--hold", "release", "60").returncode, 0)
        self.assertEqual(self.heavy("release", "--", "sh", "-c", "exit 3").returncode, 3)
        self.assertEqual(self.heavy("--release", "release").returncode, 0)
        self.wait_for(lambda: len(self.rows()) == 2, "the hold's line")
        self.assertEqual([(row["name"], row["kind"], row["exit"]) for row in self.rows()],
                         [("release", "join", "3"), ("release", "hold", "0")])

    def test_a_sourcing_script_is_in_the_history_with_its_exit_status(self):
        path = self.dir / "caller.sh"
        path.write_text(f'#!/usr/bin/env bash\nsource "{HEAVY_JOB}"\nheavy_job_begin nightly\nexit 4\n')
        path.chmod(0o755)
        self.assertEqual(subprocess.run([str(path)], env=self.env, timeout=20).returncode, 4)
        self.assertEqual([(row["name"], row["exit"]) for row in self.rows()], [("nightly", "4")])
        self.assertEqual(self.done("nightly"), ["4\n"])

    def test_a_job_run_inside_another_writes_no_record_of_its_own(self):
        self.assertEqual(self.heavy("outer", "--", str(HEAVY_JOB), "inner", "--", "true").returncode, 0)
        self.assertEqual([row["name"] for row in self.rows()], ["outer"])
        self.assertEqual(self.done("inner"), [])

    def test_the_history_survives_the_older_script_on_the_same_lock(self):
        # The older script knows nothing of it: it neither writes nor removes it.
        self.assertEqual(self.heavy("build", "--", "true").returncode, 0)
        self.assertEqual(len(self.rows()), 1)

    # The job files

    def test_a_job_writes_a_run_file_when_it_asks_and_a_done_file_when_it_ends(self):
        first, go = self.hold_open("first")
        second = self.queued("second")
        run = list(self.jobs.glob("second.*.run"))
        self.assertEqual(len(run), 1)
        self.assertRegex(run[0].name, rf"^second\.\d+\.{second.pid}\.run$")
        text = run[0].read_text()
        self.assertIn(f"pid={second.pid}\n", text)
        self.assertIn("name=second\n", text)
        self.assertIn("command=sh -c echo second", text)
        self.assertEqual(self.done("second"), [])
        go.touch()
        self.assertEqual(second.wait(timeout=20), 0)
        self.assertEqual(self.done("second"), ["0\n"])
        self.assertEqual(self.done("first"), ["0\n"])

    def test_a_waiter_that_is_stopped_writes_its_status(self):
        first, go = self.hold_open("first")
        second = self.queued("second")
        second.terminate()
        second.wait(timeout=10)
        self.assertEqual(self.done("second"), ["143\n"])
        go.touch()
        first.wait(timeout=10)

    def test_job_files_older_than_a_week_are_removed(self):
        self.jobs.mkdir()
        old = self.jobs / "build.1000000000.1.done"
        old.write_text("0\n")
        os.utime(old, (time.time() - 8 * 86400,) * 2)
        recent = self.jobs / "build.1000000001.2.done"
        recent.write_text("0\n")
        self.assertEqual(self.heavy("test", "--", "true").returncode, 0)
        self.assertFalse(old.exists())
        self.assertTrue(recent.exists())

    # --detach and --await

    def test_detach_returns_at_once_and_await_gives_the_jobs_status_once(self):
        first, go = self.hold_open("first")
        began = time.monotonic()
        job, _ = self.detach("tests", "sh", "-c", 'echo ran; exit 6')
        self.assertLess(time.monotonic() - began, 5, "--detach does not wait for the lock")
        self.assertRegex(job, r"^tests\.\d+\.\d+$")
        waiter = self.start("--await", "tests")
        time.sleep(0.5)
        self.assertIsNone(waiter.poll(), "--await waits while the job waits for the lock")
        go.touch()
        self.assertEqual(waiter.wait(timeout=20), 6)
        self.assertEqual(waiter.stdout.read(), f"heavy-job: {job} ended with exit 6\n", "one line, at the end")
        self.assertEqual(waiter.stderr.read(), "")
        self.assertTrue((self.dir / "tests.log").read_text().endswith("\nran\n"), "the job's output, after the waiting lines")
        self.assertEqual(self.heavy("--await", job).returncode, 6, "the id --detach printed works too")

    def test_await_follows_the_newest_job_of_the_name(self):
        self.assertEqual(self.heavy("build", "--", "sh", "-c", "exit 2").returncode, 2)
        time.sleep(1.1)   # job ids count in whole seconds
        go = self.dir / "go"
        job, _ = self.detach("build", "sh", "-c", 'while [ ! -e "$0" ]; do sleep 0.05; done; exit 0', str(go))
        waiter = self.start("--await", "build")
        time.sleep(0.5)
        self.assertIsNone(waiter.poll(), "not the older job's result")
        go.touch()
        self.assertEqual(waiter.wait(timeout=20), 0)

    def test_await_does_not_take_a_longer_name_for_the_name(self):
        self.assertEqual(self.heavy("build.ios", "--", "sh", "-c", "exit 9").returncode, 9)
        self.assertEqual(self.heavy("build", "--", "sh", "-c", "exit 3").returncode, 3)
        time.sleep(1.1)
        self.assertEqual(self.heavy("build.ios", "--", "sh", "-c", "exit 9").returncode, 9)
        self.assertEqual(self.heavy("--await", "build").returncode, 3)

    def test_await_of_no_such_job_gives_up_after_the_grace(self):
        result = self.heavy("--await", "nothing", DARNI_HEAVY_JOB_AWAIT_GRACE="1")
        self.assertEqual(result.returncode, 66)
        self.assertIn("no job named nothing", result.stderr)

    def test_await_waits_for_a_job_that_is_about_to_start(self):
        waiter = self.start("--await", "late", DARNI_HEAVY_JOB_AWAIT_GRACE="20")
        time.sleep(0.5)
        self.assertEqual(self.heavy("late", "--", "sh", "-c", "exit 5").returncode, 5)
        self.assertEqual(waiter.wait(timeout=20), 5)

    def test_await_with_a_timeout_is_75_and_the_job_keeps_running(self):
        go = self.dir / "go"
        job, process = self.detach("long", "sh", "-c", 'while [ ! -e "$0" ]; do sleep 0.05; done', str(go))
        result = self.heavy("--timeout", "1", "--await", "long")
        self.assertEqual(result.returncode, 75)
        self.assertIn("keeps running", result.stderr)
        self.assertTrue(self.status().startswith("held by long "))
        go.touch()
        self.assertEqual(self.heavy("--await", job).returncode, 0)

    def test_await_of_a_job_killed_without_a_word_is_70(self):
        job, process = self.detach("killed", "sleep", "30")
        self.wait_for(lambda: self.status().startswith("held by killed "), "the job to run")
        os.kill(process, signal.SIGKILL)
        result = self.heavy("--await", job)
        self.assertEqual(result.returncode, 70)
        self.assertIn("without a result", result.stderr)

    def test_detach_passes_try_on_and_refuses_inside_a_heavy_job(self):
        first, go = self.hold_open("first")
        result = self.heavy("--try", "--detach", str(self.dir / "eager.log"), "eager", "--", "true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.heavy("--await", "eager").returncode, 75)
        inside = self.heavy("--detach", str(self.dir / "x.log"), "x", "--", "true", DARNI_HEAVY_JOB_HELD="first")
        self.assertEqual(inside.returncode, 64)
        go.touch()
        first.wait(timeout=10)

    def test_detach_and_await_usage(self):
        self.assertEqual(self.heavy("--detach").returncode, 64)
        self.assertEqual(self.heavy("--detach", str(self.dir / "l"), "x").returncode, 64, "no command")
        self.assertEqual(self.heavy("--await").returncode, 64)
        self.assertEqual(self.heavy("--await", "bad name").returncode, 64)

    # Run times in --status

    def write_history(self, *rows):
        self.history.write_text("name\tkind\tstart\twait_s\trun_s\texit\n" + "".join(
            f"{name}\t{kind}\t2026-12-01T10:00:00+0400\t0\t{run}\t{code}\n" for name, kind, run, code in rows))

    def test_status_gives_the_median_run_time_of_successful_runs(self):
        self.write_history(("first", "run", 60, 0), ("first", "run", 600, 0), ("first", "run", 120, 0), ("first", "run", 5, 1),
                           ("second", "run", 1800, 0), ("other", "run", 9, 0))
        first, go = self.hold_open("first")
        second = self.queued("second")
        third = self.queued("third")
        lines = self.status().splitlines()
        self.assertRegex(lines[1], r"^  usually runs 2 min \(median of 3 runs\); about (2|1) min left$")
        self.assertEqual(lines[2], "waiting, in this order:")
        self.assertRegex(lines[3], rf"^  1\. second \(pid {second.pid}\), waiting since .*; usually 30 min$")
        self.assertRegex(lines[4], rf"^  2\. third \(pid {third.pid}\), waiting since [-0-9 :]+$")
        self.assertEqual(len(lines), 5, "no time for the whole queue: third has no history")
        third.terminate()
        third.wait(timeout=10)
        lines = self.status().splitlines()
        self.assertRegex(lines[-1], r"^the queue is through in about 3[12] min$")
        go.touch()

    def test_the_median_is_of_the_last_twenty_runs(self):
        self.write_history(*[("build", "run", 1000, 0)] * 30, *[("build", "run", 60, 0)] * 11)
        first, go = self.hold_open("first")
        self.queued("build")
        self.assertIn("usually 60 s", self.status())
        go.touch()


def kill_quietly(pid):
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass


class WithTheOlderScriptTests(HeavyJobCase):
    """The switch: checkouts that still have the script without the queue take the same lock.
    Nobody runs two jobs at once, nobody's lock or ticket is broken; an older job only does not
    stand in line. The older script is read from this repository's history."""

    @classmethod
    def setUpClass(cls):
        repo = Path(__file__).resolve().parents[4]
        shown = subprocess.run(["git", "-C", str(repo), "show", f"{BEFORE_THE_QUEUE}:shell/scripts/heavy-job.sh"], capture_output=True)
        if shown.returncode != 0:
            raise unittest.SkipTest("the script before the queue is not in this checkout's history")
        cls.old_home = tempfile.TemporaryDirectory(prefix="darni-heavy-job-old-")
        cls.addClassCleanup(cls.old_home.cleanup)
        cls.old = Path(cls.old_home.name) / "heavy-job.sh"
        cls.old.write_bytes(shown.stdout)
        cls.old.chmod(0o755)

    def job(self, name):
        return (name, "--", "sh", "-c", f'echo {name} >> "$0"; sleep 0.2; echo {name}-end >> "$0"', str(self.dir / "order.txt"))

    def assert_no_new_job_overlapped(self, ran, is_new):
        """No job of this script ran together with any other job. Two jobs of the older script can
        still run at once: its waiter can take a fresh lock of another older-script job over as
        stale (its own race, 2026-12-07, which only merging main into that checkout fixes), so
        those overlaps are allowed here and counted."""
        running, together = [], []
        for event in ran:
            if event.endswith("-end"):
                running.remove(event[:-4])
                continue
            if running and (is_new(event) or any(is_new(name) for name in running)):
                self.fail(f"a job of this script ran together with another: {event} while {running}: {ran}")
            if running:
                together.append((running[:], event))
            running.append(event)
        self.assertEqual(running, [], ran)
        return together

    def test_the_older_script_has_no_queue(self):
        self.assertNotIn("_hj_queue", self.old.read_text())
        self.assertIn("_hj_queue", HEAVY_JOB.read_text())

    def test_new_waiters_queue_behind_a_holder_from_the_older_script(self):
        go = self.dir / "go"
        holder = self.start("old-holder", "--", "sh", "-c", 'while [ ! -e "$0" ]; do sleep 0.05; done', str(go), script=self.old)
        self.wait_for(lambda: self.status().startswith("held by old-holder "), "the older script's job")
        self.assertIn("taken without a ticket, by an older heavy-job.sh", self.status())
        second = self.queued("second", *self.job("second"), DARNI_HEAVY_JOB_POLL="0.4")
        third = self.queued("third", *self.job("third"), DARNI_HEAVY_JOB_POLL="0.01")
        go.touch()
        self.assertEqual(holder.wait(timeout=20), 0)   # it removes the lock directory: the queue is not in it
        for process in (second, third):
            self.assertEqual(process.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["second", "second-end", "third", "third-end"])
        self.assertEqual(self.status(), "free")

    def test_a_waiter_from_the_older_script_gets_the_lock_of_a_new_holder(self):
        first, go = self.hold_open("first")
        self.assertNotIn("without a ticket", self.status())
        self.assertRegex(self.heavy("--status", script=self.old).stdout, rf"^held by first \(pid {first.pid}\) since ")
        self.assertEqual(self.heavy("--try", *self.job("old"), script=self.old).returncode, 75)
        old = self.start(*self.job("old"), script=self.old)
        time.sleep(0.3)
        self.assertEqual(self.order(), ["first"])
        go.touch()
        self.assertEqual(old.wait(timeout=20), 0)
        self.assertEqual(self.order(), ["first", "first-end", "old", "old-end"])
        self.assertEqual(self.heavy("--status", script=self.old).stdout, "free\n")

    def test_old_and_new_jobs_together_never_run_two_at_once(self):
        first, go = self.hold_open("first")
        jobs = []
        for number in range(3):
            jobs.append(self.queued(f"new{number}", *self.job(f"new{number}")))
            jobs.append(self.start(*self.job(f"old{number}"), script=self.old))
        go.touch()
        for process in jobs:
            self.assertEqual(process.wait(timeout=40), 0)
        ran = self.order()[2:]
        self.assertEqual(len(ran), 12)
        self.assert_no_new_job_overlapped(ran, lambda name: name.startswith("new"))
        new = [name for name in ran if name.startswith("new") and not name.endswith("-end")]
        self.assertEqual(new, ["new0", "new1", "new2"], "the jobs that queue keep their order among themselves")
        self.assertEqual(self.tickets(), [])
        self.assertEqual(self.status(), "free")

    def test_a_stale_lock_is_taken_over_by_one_of_them_only(self):
        self.stale_lock(self.dead_pid())
        jobs = [self.start(*self.job(f"job{number}"), script=self.old if number % 2 else None) for number in range(4)]
        for process in jobs:
            self.assertEqual(process.wait(timeout=40), 0)
        ran = self.order()
        self.assertEqual(len(ran), 8)
        self.assert_no_new_job_overlapped(ran, lambda name: int(name[3:]) % 2 == 0)

    def test_hold_windows_work_across_the_two_scripts(self):
        # A window of the new script, a job of the older one inside it.
        self.assertEqual(self.heavy("--hold", "release", "60").returncode, 0)
        result = self.heavy("release", "--", "sh", "-c", "echo inside $DARNI_HEAVY_JOB_HELD", script=self.old)
        self.assertEqual((result.returncode, result.stdout), (0, "inside release\n"), result.stderr)
        self.assertEqual(self.heavy("--try", "other", "--", "true", script=self.old).returncode, 75)
        self.assertEqual(self.heavy("--release", "release", script=self.old).stdout, "released release\n")
        self.assertEqual(self.status(), "free")
        # A window of the older script, a job of the new one inside it; another new job waits.
        self.assertEqual(self.heavy("--hold", "perf", "60", script=self.old).returncode, 0)
        result = self.heavy("perf", "--", "sh", "-c", "echo inside $DARNI_HEAVY_JOB_HELD")
        self.assertEqual((result.returncode, result.stdout), (0, "inside perf\n"), result.stderr)
        waiting = self.queued("other", *self.job("other"))
        self.assertEqual(self.heavy("--release", "perf").stdout, "released perf\n")
        self.assertEqual(waiting.wait(timeout=20), 0)
        self.assertEqual(self.tickets(), [])


if __name__ == "__main__":
    unittest.main()
