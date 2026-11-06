#include <cassert>
#include <cstdarg>
#include <cstring>
#include "core.cpp"
#include "../../../core/bride.c"

static JNIEnv *test_env;
static bool pending_exception;
static bool callback_throws;
static bool retain_fails;
static jboolean callback_result;
static int callback_calls;
static int native_starts;
static void *native_callback;
static const auto callback = reinterpret_cast<jobject>(1);

void jni_attach_thread(scoped_jni *scope) { scope->env = test_env; }
void jni_detach_thread(const scoped_jni *) {}
bool jni_clear_exception(JNIEnv *env) {
    if (!env->ExceptionCheck()) return false;
    env->ExceptionClear();
    return true;
}
char *jni_get_string(JNIEnv *, jstring) { return nullptr; }
static jboolean JNICALL exception_check(JNIEnv *) { return pending_exception; }
static void JNICALL exception_clear(JNIEnv *) { pending_exception = false; }
static jboolean JNICALL call_boolean(JNIEnv *, jobject obj, jmethodID method, va_list args) {
    assert(obj == callback && method == reinterpret_cast<jmethodID>(2));
    assert(va_arg(args, jint) == 42);
    ++callback_calls;
    pending_exception = callback_throws;
    return callback_result;
}
static jobject JNICALL retain(JNIEnv *, jobject value) {
    if (retain_fails) { pending_exception = true; return nullptr; }
    return value;
}
static jclass JNICALL lookup(JNIEnv *, const char *) { return reinterpret_cast<jclass>(3); }
static jint JNICALL raise(JNIEnv *, jclass, const char *) { pending_exception = true; return 0; }
static void JNICALL delete_local(JNIEnv *, jobject) {}
extern "C" GoUint8 startTUN(void *cb, int, char *, char *, char *) {
    ++native_starts;
    native_callback = cb;
    return cb != nullptr;
}

int main() {
    JNINativeInterface_ methods{};
    methods.CallBooleanMethodV = call_boolean;
    methods.ExceptionCheck = exception_check;
    methods.ExceptionClear = exception_clear;
    methods.NewGlobalRef = retain;
    methods.FindClass = lookup;
    methods.ThrowNew = raise;
    methods.DeleteLocalRef = delete_local;
    JNIEnv env{&methods};
    test_env = &env;
    m_tun_interface_protect = reinterpret_cast<jmethodID>(2);
    protect_func = &call_tun_interface_protect_impl;
    callback_result = JNI_TRUE;
    assert(protect(callback, 42) == 1);
    callback_result = JNI_FALSE;
    assert(protect(callback, 42) == 0);
    callback_throws = true;
    callback_result = JNI_TRUE; // Even a nominal true is rejected with an exception.
    assert(protect(callback, 42) == 0 && !pending_exception);
    callback_throws = false;
    pending_exception = true;
    assert(protect(callback, 42) == 0 && !pending_exception);
    assert(callback_calls == 3);
    assert(protect(nullptr, 42) == 0);
    m_tun_interface_protect = nullptr;
    assert(protect(callback, 42) == 0);
    protect_func = nullptr;
    assert(protect(callback, 42) == 0);
    assert(callback_calls == 3);

    retain_fails = true;
    Java_com_follow_clash_core_Core_startTun(&env, nullptr, 7, callback, nullptr, nullptr, nullptr);
    assert(native_starts == 1 && native_callback == nullptr && pending_exception);
    pending_exception = false;
    retain_fails = false;
    Java_com_follow_clash_core_Core_startTun(&env, nullptr, 7, callback, nullptr, nullptr, nullptr);
    assert(native_starts == 2 && native_callback == callback && !pending_exception);
}
