#!/usr/bin/env python3
"""Compile live plugin Kotlin and run offline JVM fixtures beneath the pinned guard."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys


HERE = Path(__file__).resolve().parent
FORK = HERE.parents[2]
DIFF = FORK.parent
CACHE = Path.home() / ".gradle/caches/modules-2/files-2.1"
JAVA_HOME = Path("/usr/lib/jvm/java-17-openjdk-amd64")
GUARD_SHA256 = "9d9a7ec259c49c0031e400310b76317bee41cbb0d7e2860a793631bd7e75c473"
NETWORK_CALL = re.compile(
    r"\b(socket|socketpair|connect|bind|listen|accept|accept4|sendto|sendmsg|"
    r"sendmmsg|recvfrom|recvmsg|recvmmsg|getsockname|getpeername|getsockopt|"
    r"setsockopt|shutdown)\("
)


def artifact(group, name, version):
    matches = list((CACHE / group / name / version).glob(f"*/{name}-{version}.jar"))
    if len(matches) != 1:
        raise SystemExit(f"Need one already-cached {group}:{name}:{version}, found {matches}")
    return matches[0]


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def network_calls(trace):
    return [line for line in trace.splitlines() if NETWORK_CALL.search(line)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--guard", type=Path, required=True)
    parser.add_argument("--java-home", type=Path, default=JAVA_HOME,
                        help="Already-installed offline JDK; never downloaded or modified")
    parser.add_argument("--repetitions", type=int, default=1)
    args = parser.parse_args()
    if args.repetitions < 1:
        parser.error("--repetitions must be positive")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    guard = args.guard.resolve(strict=True)
    if sha(guard) != GUARD_SHA256:
        parser.error("Guard differs from the reviewed deny-socket policy")
    java_home = args.java_home.resolve(strict=True)
    java_binary = java_home / "bin/java"
    javap_binary = java_home / "bin/javap"
    if not java_binary.is_file() or not javap_binary.is_file():
        parser.error("--java-home must contain existing bin/java and bin/javap")
    compiler = [
        artifact("org.jetbrains.kotlin", "kotlin-compiler-embeddable", "2.2.20"),
        artifact("org.jetbrains.kotlin", "kotlin-stdlib", "2.2.20"),
        artifact("org.jetbrains.kotlin", "kotlin-script-runtime", "2.2.20"),
        artifact("org.jetbrains.kotlin", "kotlin-reflect", "1.6.10"),
        artifact("org.jetbrains.kotlin", "kotlin-daemon-embeddable", "2.2.20"),
        artifact("org.jetbrains.kotlinx", "kotlinx-coroutines-core-jvm", "1.8.0"),
        artifact("org.jetbrains", "annotations", "13.0"),
    ]
    runtime = [
        artifact("org.jetbrains.kotlin", "kotlin-stdlib", "2.2.20"),
        artifact("org.jetbrains.kotlinx", "kotlinx-coroutines-core-jvm", "1.10.2"),
        artifact("org.jetbrains.kotlinx", "kotlinx-coroutines-test-jvm", "1.10.2"),
        artifact("org.jetbrains", "annotations", "13.0"),
    ]
    production = FORK / "android/app/src/main/kotlin/com/follow/clash/plugins"
    sources = [production / "ServicePlugin.kt", production / "MainThreadResult.kt"]
    sources += sorted(HERE.glob("*.kt")) + sorted((HERE / "stubs").glob("*.kt"))
    inputs = list(dict.fromkeys(sources + compiler + runtime +
                                [guard, Path(__file__).resolve(), java_binary, javap_binary]))
    initial = {str(p): sha(p) for p in inputs}
    manifest = {
        "inputs_before": initial, "commands": [], "results": {}, "cwd": str(DIFF),
        "status": "not-started", "compile_attempted": False, "fixtures_attempted": False,
        "fixtures_executed": False, "fixture_repetitions_requested": args.repetitions,
    }
    (out / "tmp").mkdir(exist_ok=True)
    env = os.environ | {"TMPDIR": str(out / "tmp")}
    for key in ("JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "LD_PRELOAD"):
        env.pop(key, None)

    def run(label, child):
        if sha(guard) != GUARD_SHA256:
            raise RuntimeError("Guard changed before child launch")
        command = ["strace", "-f", "-qq", "-e", "trace=network", "-o",
                   str(out / f"{label}.network.trace"), sys.executable, str(guard), *child]
        manifest["commands"].append({"label": label, "argv": command, "cwd": str(DIFF)})
        manifest["status"] = f"running:{label}"
        manifest["compile_attempted"] |= label == "compile"
        manifest["fixtures_attempted"] |= label == "fixtures"
        result = {"exit": None, "timed_out": False}
        manifest["results"][label] = result
        try:
            with (out / f"{label}.log").open("w") as log:
                completed = subprocess.run(command, cwd=DIFF, env=env, stdout=log,
                                           stderr=subprocess.STDOUT, timeout=180)
            result["exit"] = completed.returncode
        except subprocess.TimeoutExpired:
            result["timed_out"] = True
        finally:
            trace_path = out / f"{label}.network.trace"
            trace = trace_path.read_text() if trace_path.exists() else ""
            result["network_trace_present"] = trace_path.is_file()
            result["network_trace_lines"] = len(trace.splitlines())
            result["network_syscalls"] = network_calls(trace)
            result["sigsys"] = "SIGSYS" in trace
        print((out / f"{label}.log").read_text(), end="", flush=True)
        if result["exit"] != 0 or not result["network_trace_present"] or result["network_syscalls"]:
            manifest["status"] = f"blocked:{label}"
            raise SystemExit(1)
        manifest["fixtures_executed"] |= label == "fixtures"

    java = [str(java_binary), "-Xmx512m", "-XX:-UsePerfData", "-XX:+DisableAttachMechanism"]
    fixture = out / "event-retirement.jar"
    try:
        run("jdk-preflight", java + ["-version"])
        run("compile", java + ["-cp", os.pathsep.join(map(str, compiler)),
                               "org.jetbrains.kotlin.cli.jvm.K2JVMCompiler", "-no-stdlib",
                               "-no-reflect", "-jvm-target", "17", "-classpath",
                               os.pathsep.join(map(str, runtime)), "-d", str(fixture),
                               *map(str, sources)])
        manifest["compiled_fixture_sha256"] = sha(fixture)
        run("fixtures", java + ["-cp", os.pathsep.join(map(str, [fixture] + runtime)),
                                "host.EventRetirementFixtureKt", str(args.repetitions)])
        core = runtime[1]
        for label, classes in (
            ("coroutine-scope-bytecode", ["kotlinx.coroutines.CoroutineScopeKt"]),
            ("coroutine-launch-bytecode", ["kotlinx.coroutines.BuildersKt__Builders_commonKt",
                                          "kotlinx.coroutines.CoroutineStart"]),
            ("coroutine-dispatch-bytecode", ["kotlinx.coroutines.DispatchedTask"]),
        ):
            run(label, [str(javap_binary), "-c", "-p", "-classpath", str(core), *classes])
        manifest["status"] = "passed"
    finally:
        manifest["inputs_after"] = {str(p): sha(p) for p in inputs}
        manifest["inputs_preserved"] = manifest["inputs_after"] == initial
        if not manifest["inputs_preserved"]:
            manifest["status"] = "failed:input-preservation"
        (out / "run-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    if not manifest["inputs_preserved"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
