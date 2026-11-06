#include <cassert>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <jni.h>
#include <pthread.h>

static bool reject_tls_value;

static int store_detach_value(pthread_key_t key, const void *value) {
    return reject_tls_value ? EINVAL : pthread_setspecific(key, value);
}

#define pthread_setspecific store_detach_value
#include "../../core/src/main/cpp/jni_helper.cpp"
#undef pthread_setspecific

static thread_local bool mock_attached;
static int get_env_calls;
static int daemon_attach_calls;
static int normal_attach_calls;
static int detach_calls;
static JNIEnv *thread_env;

static jint JNICALL get_env(JavaVM *, void **value, jint version) {
    assert(version == JNI_VERSION_1_6);
    ++get_env_calls;
    *value = mock_attached ? thread_env : nullptr;
    return mock_attached ? JNI_OK : JNI_EDETACHED;
}

static jint JNICALL attach_daemon(JavaVM *, void **value, void *args) {
    assert(!mock_attached && args == nullptr);
    ++daemon_attach_calls;
    mock_attached = true;
    *value = thread_env;
    return JNI_OK;
}

static jint JNICALL attach_normal(JavaVM *, void **, void *) {
    ++normal_attach_calls;
    return JNI_ERR;
}

static jint JNICALL detach(JavaVM *) {
    assert(mock_attached);
    ++detach_calls;
    mock_attached = false;
    return JNI_OK;
}

static void reset_counts() {
    get_env_calls = daemon_attach_calls = normal_attach_calls = detach_calls = 0;
}

static void *borrowed_thread(void *) {
    mock_attached = true;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
    }
    assert(mock_attached && detach_calls == 0);
    assert(pthread_getspecific(detach_key) == nullptr);
    return nullptr;
}

static void *cached_thread(void *) {
    mock_attached = false;
    for (int i = 0; i < 3; ++i) {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
        assert(mock_attached && detach_calls == 0);
        assert(pthread_getspecific(detach_key) == thread_env);
    }
    assert(daemon_attach_calls == 1 && get_env_calls == 3 && detach_calls == 0);
    return nullptr;
}

static void *fallback_thread(void *) {
    mock_attached = false;
    for (int i = 0; i < 2; ++i) {
        {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 1 && mock_attached);
            assert(pthread_getspecific(detach_key) == nullptr);
        }
        assert(!mock_attached && detach_calls == i + 1);
    }
    return nullptr;
}

static void run_thread(void *(*body)(void *)) {
    pthread_t thread;
    assert(pthread_create(&thread, nullptr, body, nullptr) == 0);
    assert(pthread_join(thread, nullptr) == 0);
    assert(normal_attach_calls == 0);
}

int main() {
    JNIInvokeInterface_ methods{};
    methods.GetEnv = get_env;
    methods.AttachCurrentThreadAsDaemon = attach_daemon;
    methods.AttachCurrentThread = attach_normal;
    methods.DetachCurrentThread = detach;
    JavaVM vm{&methods};
    JNIEnv env{};
    global_vm = &vm;
    thread_env = &env;
    assert(pthread_key_create(&detach_key, detach_current_thread) == 0);
    detach_key_ready = true;

    reset_counts();
    run_thread(borrowed_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 0 && detach_calls == 0);

    reset_counts();
    run_thread(cached_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = false;
    run_thread(fallback_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 2 && detach_calls == 2);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = true;
    run_thread(fallback_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 2 && detach_calls == 2);

    assert(pthread_key_delete(detach_key) == 0);
    std::puts("JNI daemon-thread lifetime: 4 cases passed (mock VM, host pthreads)");
}
