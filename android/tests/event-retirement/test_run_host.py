#!/usr/bin/env python3
"""Runner control-flow tests only; these do not compile or execute Kotlin."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("event_retirement_runner", HERE / "run_host.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
GUARD = runner.DIFF / "verification/restore-workers-direct-20261025/go-config/resource_guard.py"
SCRATCH = runner.DIFF / "verification/restoration-resume-20261025T1648Z/android-recovery"


class RunnerTests(unittest.TestCase):
    def test_network_calls_are_not_signal_or_stack_lines(self):
        trace = "17 --- SIGSEGV ---\n17 +++ killed by SIGSYS +++\n > libc(__socket+0xb)\n"
        self.assertEqual(runner.network_calls(trace), [])
        self.assertEqual(runner.network_calls(trace + "17 socket(AF_UNIX, SOCK_STREAM, 0) = 41\n"),
                         ["17 socket(AF_UNIX, SOCK_STREAM, 0) = 41"])

    def blocked_run(self, trace, returncode=0, timeout=False):
        with tempfile.TemporaryDirectory(dir=SCRATCH) as directory:
            out = Path(directory)
            argv = [str(HERE / "run_host.py"), "--output", str(out), "--guard", str(GUARD)]

            def child(command, **kwargs):
                self.assertEqual(kwargs["cwd"], runner.DIFF)
                self.assertEqual(command[:5], ["strace", "-f", "-qq", "-e", "trace=network"])
                self.assertEqual(Path(command[8]), GUARD)
                self.assertNotIn("LD_PRELOAD", kwargs["env"])
                self.assertNotIn("JAVA_TOOL_OPTIONS", kwargs["env"])
                self.assertEqual(command[-1], "-version")
                if trace is not None:
                    (out / "jdk-preflight.network.trace").write_text(trace)
                if timeout:
                    raise subprocess.TimeoutExpired(command, kwargs["timeout"])
                return subprocess.CompletedProcess(command, returncode)

            with patch.object(sys, "argv", argv), patch.object(runner.subprocess, "run", side_effect=child) as run:
                with patch.dict(os.environ, {"JAVA_TOOL_OPTIONS": "unreviewed", "LD_PRELOAD": "unreviewed"}):
                    with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit):
                        runner.main()
            self.assertEqual(run.call_count, 1)
            manifest = json.loads((out / "run-manifest.json").read_text())
            self.assertEqual(manifest["status"], "blocked:jdk-preflight")
            self.assertFalse(manifest["compile_attempted"])
            self.assertFalse(manifest["fixtures_attempted"])
            self.assertFalse(manifest["fixtures_executed"])
            self.assertTrue(manifest["inputs_preserved"])
            self.assertEqual(manifest["inputs_before"], manifest["inputs_after"])
            return manifest["results"]["jdk-preflight"]

    def test_sigsys_preflight_stops_before_compilation(self):
        result = self.blocked_run("17 socket(AF_UNIX, SOCK_STREAM, 0) = 41\n17 +++ killed by SIGSYS +++\n", -31)
        self.assertEqual(result["exit"], -31)
        self.assertTrue(result["sigsys"])
        self.assertEqual(len(result["network_syscalls"]), 1)

    def test_timeout_is_recorded_without_compile_retry(self):
        result = self.blocked_run("", timeout=True)
        self.assertTrue(result["timed_out"])
        self.assertIsNone(result["exit"])

    def test_missing_trace_cannot_pass(self):
        result = self.blocked_run(None)
        self.assertFalse(result["network_trace_present"])

    def test_zero_exit_with_network_call_cannot_pass(self):
        result = self.blocked_run("17 connect(4, {sa_family=AF_UNIX}, 2) = -1 ENOENT\n")
        self.assertEqual(result["exit"], 0)
        self.assertEqual(len(result["network_syscalls"]), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
