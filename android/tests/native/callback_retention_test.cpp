#include <cassert>
#include <cstdlib>
#include <cstring>

#include "core.cpp"

static JNIEnv *test_env;
static bool pending_exception;
static bool retain_fails;
static bool retain_sets_exception;
static int retain_calls;
static int delete_global_calls;
static int find_class_calls;
static int throw_calls;
static int delete_local_calls;
static int action_calls;
static int setup_calls;
static int listener_calls;
static jobject action_callback;
static jobject setup_callback;
static jobject event_listener;
static char *action_data;
static char *init_params;
static char *setup_params;

static const auto callback = reinterpret_cast<jobject>(1);
static const auto replacement_listener = reinterpret_cast<jobject>(2);
static const auto error_class = reinterpret_cast<jclass>(3);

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
    return strdup("payload");
}

static jobject JNICALL retain(JNIEnv *, jobject value) {
    ++retain_calls;
    if (retain_fails) {
        pending_exception = retain_sets_exception;
        return nullptr;
    }
    return value;
}

static jboolean JNICALL exception_check(JNIEnv *) {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static void JNICALL exception_clear(JNIEnv *) {
    pending_exception = false;
}

static jclass JNICALL lookup_class(JNIEnv *, const char *name) {
    assert(std::strcmp(name, "java/lang/IllegalStateException") == 0);
    ++find_class_calls;
    return error_class;
}

static jint JNICALL throw_new(JNIEnv *, jclass clazz, const char *message) {
    assert(clazz == error_class);
    assert(std::strcmp(message, "Unable to retain action callback") == 0 ||
           std::strcmp(message, "Unable to retain event listener") == 0 ||
           std::strcmp(message, "Unable to retain setup callback") == 0);
    ++throw_calls;
    pending_exception = true;
    return 0;
}

static void JNICALL delete_global(JNIEnv *, jobject) {
    ++delete_global_calls;
}

static void JNICALL delete_local(JNIEnv *, jobject) {
    ++delete_local_calls;
}

extern "C" void invokeAction(void *callback, char *data) {
    ++action_calls;
    action_callback = static_cast<jobject>(callback);
    action_data = data;
}

extern "C" void quickSetup(void *callback, char *init, char *setup) {
    ++setup_calls;
    setup_callback = static_cast<jobject>(callback);
    init_params = init;
    setup_params = setup;
}

extern "C" void setEventListener(void *listener) {
    ++listener_calls;
    event_listener = static_cast<jobject>(listener);
}

static void reset_state() {
    pending_exception = false;
    retain_fails = false;
    retain_sets_exception = false;
    retain_calls = delete_global_calls = find_class_calls = 0;
    throw_calls = delete_local_calls = 0;
    action_calls = setup_calls = listener_calls = 0;
    action_callback = setup_callback = event_listener = nullptr;
    free(action_data);
    free(init_params);
    free(setup_params);
    action_data = init_params = setup_params = nullptr;
}

int main() {
    JNINativeInterface_ methods{};
    methods.NewGlobalRef = retain;
    methods.ExceptionCheck = exception_check;
    methods.ExceptionClear = exception_clear;
    methods.FindClass = lookup_class;
    methods.ThrowNew = throw_new;
    methods.DeleteGlobalRef = delete_global;
    methods.DeleteLocalRef = delete_local;
    JNIEnv env{&methods};
    test_env = &env;

    reset_state();
    retain_fails = true;
    retain_sets_exception = true;
    Java_com_follow_clash_core_Core_invokeAction(&env, nullptr, nullptr, callback);
    assert(action_calls == 0 && retain_calls == 1 && throw_calls == 0);
    assert(pending_exception);

    reset_state();
    retain_fails = true;
    Java_com_follow_clash_core_Core_invokeAction(&env, nullptr, nullptr, callback);
    assert(action_calls == 0 && retain_calls == 1 && throw_calls == 1);
    assert(find_class_calls == 1 && pending_exception);

    reset_state();
    Java_com_follow_clash_core_Core_invokeAction(&env, nullptr, nullptr, callback);
    assert(action_calls == 1 && action_callback == callback);
    assert(std::strcmp(action_data, "payload") == 0);

    reset_state();
    retain_fails = true;
    retain_sets_exception = true;
    Java_com_follow_clash_core_Core_quickSetup(&env, nullptr, nullptr, nullptr, callback);
    assert(setup_calls == 0 && retain_calls == 1 && throw_calls == 0);
    assert(pending_exception);

    reset_state();
    Java_com_follow_clash_core_Core_quickSetup(&env, nullptr, nullptr, nullptr, callback);
    assert(setup_calls == 1 && setup_callback == callback);
    assert(std::strcmp(init_params, "payload") == 0);
    assert(std::strcmp(setup_params, "payload") == 0);

    reset_state();
    event_listener = replacement_listener;
    retain_fails = true;
    retain_sets_exception = true;
    Java_com_follow_clash_core_Core_setEventListener(&env, nullptr, callback);
    assert(listener_calls == 0 && event_listener == replacement_listener);
    assert(pending_exception);

    reset_state();
    event_listener = replacement_listener;
    retain_fails = true;
    Java_com_follow_clash_core_Core_setEventListener(&env, nullptr, callback);
    assert(listener_calls == 0 && event_listener == replacement_listener);
    assert(throw_calls == 1 && pending_exception);

    reset_state();
    Java_com_follow_clash_core_Core_setEventListener(&env, nullptr, callback);
    assert(listener_calls == 1 && event_listener == callback);
    Java_com_follow_clash_core_Core_setEventListener(&env, nullptr, nullptr);
    assert(listener_calls == 2 && event_listener == nullptr);

    reset_state();
    assert(delete_global_calls == 0 && delete_local_calls == 0);
}
