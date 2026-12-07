//go:build android && cgo

package core

//#include "bride.h"
import "C"
import "unsafe"

func protect(callback unsafe.Pointer, fd int) bool {
	return C.protect(callback, C.int(fd)) == 1
}

func resolveProcess(callback unsafe.Pointer, protocol int, source, target string, uid int) string {
	s := C.CString(source)
	defer C.free(unsafe.Pointer(s))
	t := C.CString(target)
	defer C.free(unsafe.Pointer(t))
	return takeCString(C.resolve_process(callback, C.int(protocol), s, t, C.int(uid)))
}

func invokeResult(callback unsafe.Pointer, data string) {
	s := C.CString(data)
	defer C.free(unsafe.Pointer(s))
	C.result(callback, s)
}

func releaseObject(callback unsafe.Pointer) {
	C.release_object(callback)
}

func takeCString(s *C.char) string {
	defer C.free_string(s)
	return C.GoString(s)
}

type nativeTunCallbacks struct{ callback unsafe.Pointer }

func (c *nativeTunCallbacks) Protect(fd int) bool                                { return protect(c.callback, fd) }
func (c *nativeTunCallbacks) ResolveUid(protocol int, source, target string) int { return -1 }
func (c *nativeTunCallbacks) ResolvePackage(uid int) string                      { return "" }
func (c *nativeTunCallbacks) ResolveProcess(protocol int, source, target string, uid int) string {
	return resolveProcess(c.callback, protocol, source, target, uid)
}
func (c *nativeTunCallbacks) Release() { releaseObject(c.callback); c.callback = nil }

//export invokeAction
func invokeAction(callback unsafe.Pointer, data *C.char) {
	completion := &responseCompletion{sink: func(b []byte) error { invokeResult(callback, string(b)); return nil }, release: func() { releaseObject(callback) }}
	InvokeMethod(takeCString(data), func(b []byte) { completion.finish(func() []byte { return b }) })
}

//export startTUN
func startTUN(callback unsafe.Pointer, fd C.int, stack, address, dns *C.char) bool {
	s, a, d := takeCString(stack), takeCString(address), takeCString(dns)
	if callback == nil {
		if fd != 0 {
			closeNativeFD(int(fd))
		}
		return false
	}
	return StartTun(&nativeTunCallbacks{callback}, int(fd), s, a, d, "")
}

//export quickSetup
func quickSetup(callback unsafe.Pointer, initParams, setupParams *C.char) {
	i, s := takeCString(initParams), takeCString(setupParams)
	completion := &responseCompletion{sink: func(b []byte) error { invokeResult(callback, string(b)); return nil }, release: func() { releaseObject(callback) }}
	QuickSetup(i, s, func(result string) { completion.finish(func() []byte { return []byte(result) }) })
}

var nativeEventListener unsafe.Pointer

//export setEventListener
func setEventListener(listener unsafe.Pointer) {
	eventListenerLock.Lock()
	old := nativeEventListener
	nativeEventListener = listener
	if listener == nil {
		eventListener = nil
	} else {
		eventListener = func(data []byte) { invokeResult(listener, string(data)) }
	}
	listening.Store(listener != nil)
	if old != nil {
		releaseObject(old)
	}
	eventListenerLock.Unlock()
	if listener == nil {
		stopRouteWatch()
	}
}

//export getTotalTraffic
func getTotalTraffic(onlyProxy bool) *C.char { return C.CString(GetTotalTraffic(onlyProxy)) }

//export getTraffic
func getTraffic(onlyProxy bool) *C.char { return C.CString(GetTraffic(onlyProxy)) }

//export stopTun
func stopTun() { StopTun() }

//export forceGC
func forceGC() { ForceGC() }

//export updateDns
func updateDns(data *C.char) { UpdateDns(takeCString(data)) }

//export suspend
func suspend(suspended bool) { handleNativeSuspend(suspended) }
