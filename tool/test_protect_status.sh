#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
java_home="${JAVA_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
for abi in arm64-v8a armeabi-v7a x86_64; do
  cmp core/bride.h "android/core/src/main/cpp/includes/$abi/bride.h"
done
  "${CXX:-g++}" -std=c++17 -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -I"$java_home/include" -I"$java_home/include/linux" \
    -Iandroid/core/src/main/cpp -Iandroid/core/src/main/cpp/includes/arm64-v8a \
    android/tests/native/protect_status_test.cpp -o "$out/protect_status_test"
  "$out/protect_status_test"
echo 'JNI -> C bridge true/false/exception/null/retention failure passed (all ABI bridge headers verified identical)'
python3 - "$out" <<'PY'
import pathlib, re, sys
out = pathlib.Path(sys.argv[1])
core = pathlib.Path('core')
for name in ('bride.go', 'bride.c', 'bride.h'):
    text = (core / name).read_text()
    text = text.replace('//go:build android && cgo\n', '')
    (out / name).write_text(text)
lib = (core / 'lib.go').read_text()
handler = re.search(r'type TunHandler struct \{.*?\n\}', lib, re.S).group().replace('*sing_tun.Listener', '*struct{}')
protect = re.search(r'func \(th \*TunHandler\) handleProtect\(fd int\) error \{.*?\n\}', lib, re.S).group()
hook = re.search(r'dialer.DefaultSocketHook = (func\(network, address string, conn syscall.RawConn\) error \{.*?\n\t\t\})', lib, re.S).group(1)
errors = '\n'.join(re.search(r'\b'+name+r'\s*= errors.New\([^\n]+', lib).group() for name in ('errBlocked','errTunNotReady','errProtectFailed'))
(out / 'protect.go').write_text('package main\nimport("errors";"sync";"sync/atomic";"syscall";"unsafe")\n'+handler+'\n'+protect+'\nvar (\n'+errors+'\nactiveTunHandler atomic.Pointer[TunHandler]\n)\nvar platform = struct { ShouldBlockConnection func() bool }{func() bool {return false}}\nvar socketHook = '+hook+'\n')
startup = re.search(r'func handleStartTun\(callback unsafe.Pointer, fd int, stack, address, dns string\) bool \{.*?\n\}', lib, re.S).group()
with (out / 'protect.go').open('a') as f:
    f.write('\nvar tunLock sync.Mutex\nvar tunHandler *TunHandler\nvar started bool\nfunc stopTunLocked() {}\nfunc logError(string) {}\nfunc (th *TunHandler) start(int,string,string,string) bool { started = true; return true }\n'+startup+'\n')
(out / 'go.mod').write_text('module protectfixture\ngo 1.21\n')
(out / 'status.go').write_text('''package main
/*
#include "bride.h"
static int status;
static int calls;
static int stub(void *cb, int fd) { calls++; return status; }
static void configure(int value) { status = value; calls = 0; protect_func = stub; }
static int call_count(void) { return calls; }
*/
import "C"
func setStatus(value int) { C.configure(C.int(value)) }
func protectCalls() int { return int(C.call_count()) }
''')
(out / 'protect_test.go').write_text(pathlib.Path('core/testdata/protect_status_go_test.go.txt').read_text())
PY
(cd "$out" && CGO_ENABLED=1 GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local /opt/go/bin/go test -v .)
echo 'Offline production Go bridge/handleProtect/socket Control fixture passed'
