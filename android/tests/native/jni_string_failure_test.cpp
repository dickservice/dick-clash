#include <cassert>
#include <cstdarg>
#include <cstring>

#include "core.cpp"

static JNIEnv *test_env;
static bool pending_exception;
static int new_string_calls;
static int delete_local_calls;
static int java_callback_calls;
static int resolver_calls;
static int fail_on_new_string_call;

static const auto callback = reinterpret_cast<jobject>(1);
static const auto constructed_string = reinterpret_cast<jstring>(2);

void jni_attach_thread(scoped_jni *scope) { scope->env = test_env; }
void jni_detach_thread(const scoped_jni *) {}

bool jni_clear_exception(JNIEnv *env) {
    if (env->ExceptionCheck() == JNI_FALSE) {
        return false;
    }
    env->ExceptionClear();
    return true;
}

char *jni_get_string(JNIEnv *, jstring) {
    return strdup("");
}

jstring jni_new_string(JNIEnv *, const char *) {
    ++new_string_calls;
    if (new_string_calls == fail_on_new_string_call) {
        pending_exception = true;
        return nullptr;
    }
    return constructed_string;
}

static jboolean JNICALL exception_check(JNIEnv *) {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static void JNICALL exception_clear(JNIEnv *) {
    pending_exception = false;
}

static void JNICALL delete_local(JNIEnv *, jobject) {
    ++delete_local_calls;
}

static jobject JNICALL call_object(JNIEnv *, jobject, jmethodID, va_list) {
    ++resolver_calls;
    return nullptr;
}

static void JNICALL call_void(JNIEnv *, jobject object, jmethodID method, va_list args) {
    assert(object == callback);
    assert(method == m_invoke_interface_result);
    assert(va_arg(args, jstring) == nullptr);
    ++java_callback_calls;
}

int main() {
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = exception_check;
    methods.ExceptionClear = exception_clear;
    methods.DeleteLocalRef = delete_local;
    methods.CallObjectMethodV = call_object;
    methods.CallVoidMethodV = call_void;
    JNIEnv env{&methods};
    test_env = &env;
    m_invoke_interface_result = reinterpret_cast<jmethodID>(2);
    m_tun_interface_resolve_process = reinterpret_cast<jmethodID>(3);

    fail_on_new_string_call = 1;
    auto result = call_tun_interface_resolve_process_impl(callback, 6, "source", "target", 42);
    assert(result != nullptr && std::strcmp(result, "") == 0);
    free(result);
    assert(new_string_calls == 1);
    assert(resolver_calls == 0);
    assert(delete_local_calls == 0);
    assert(!pending_exception);

    new_string_calls = 0;
    delete_local_calls = 0;
    fail_on_new_string_call = 2;
    result = call_tun_interface_resolve_process_impl(callback, 6, "source", "target", 42);
    assert(result != nullptr && std::strcmp(result, "") == 0);
    free(result);
    assert(new_string_calls == 2);
    assert(resolver_calls == 0);
    assert(delete_local_calls == 1);
    assert(!pending_exception);

    pending_exception = false;
    new_string_calls = 0;
    delete_local_calls = 0;
    fail_on_new_string_call = 1;
    call_invoke_interface_result_impl(callback, "payload");

    assert(new_string_calls == 1);
    assert(java_callback_calls == 0);
    assert(!pending_exception);
    assert(delete_local_calls == 0);
}
