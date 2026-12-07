#include <cassert>
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <jni.h>
#include <pthread.h>
#include <sched.h>
#include <csignal>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// Injection is per-thread so one failed TLS write can coexist with a healthy
// cache on another thread, without a shared mutable fault switch/data race.
static thread_local bool reject_tls_value;

static int store_detach_value(pthread_key_t key, const void *value) {
    return reject_tls_value ? EINVAL : pthread_setspecific(key, value);
}

#define pthread_setspecific store_detach_value
#include "../../core/src/main/cpp/jni_helper.cpp"
#undef pthread_setspecific

static thread_local bool mock_attached;
static std::atomic<int> get_env_calls;
static std::atomic<int> daemon_attach_calls;
static std::atomic<int> normal_attach_calls;
static std::atomic<int> detach_calls;
static JNIEnv *thread_env;
static thread_local JNIEnv *thread_env_override;

static JNIEnv *current_thread_env() {
    return thread_env_override != nullptr ? thread_env_override : thread_env;
}

static jint JNICALL get_env(JavaVM *, void **value, jint version) {
    assert(version == JNI_VERSION_1_6);
    ++get_env_calls;
    *value = mock_attached ? current_thread_env() : nullptr;
    return mock_attached ? JNI_OK : JNI_EDETACHED;
}

static jint JNICALL attach_daemon(JavaVM *, void **value, void *args) {
    assert(!mock_attached && args == nullptr);
    ++daemon_attach_calls;
    mock_attached = true;
    *value = current_thread_env();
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

// JVM-owned threads remain borrowed even when native TLS caching is unavailable.
// A synchronous re-entry must not acquire scope ownership or detach either scope.
static void *nested_borrowed_thread(void *) {
    mock_attached = true;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == nullptr);
        {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 0);
            assert(mock_attached && detach_calls == 0);
        }
        assert(mock_attached && detach_calls == 0);
    }
    assert(mock_attached && detach_calls == 0);
    assert(get_env_calls == 2 && daemon_attach_calls == 0);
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

static void *nested_cached_thread(void *) {
    mock_attached = false;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == thread_env);
        reject_tls_value = true;
        {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 0);
            {
                ATTACH_JNI();
                assert(env == thread_env && _jni.require_release == 0);
                assert(mock_attached && detach_calls == 0);
                assert(pthread_getspecific(detach_key) == thread_env);
            }
            assert(mock_attached && detach_calls == 0);
        }
        assert(mock_attached && detach_calls == 0);
        assert(pthread_getspecific(detach_key) == thread_env);
    }
    assert(mock_attached && detach_calls == 0);
    assert(get_env_calls == 3 && daemon_attach_calls == 1);
    assert(pthread_getspecific(detach_key) == thread_env);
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

static void *rejected_fallback_thread(void *arg) {
    reject_tls_value = true;
    return fallback_thread(arg);
}

// A JNI callback can synchronously re-enter native code while the outer scope
// owns a fallback attachment. The borrowed inner scope must not detach it.
static void *nested_fallback_thread(void *) {
    mock_attached = false;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 1 && mock_attached);
        assert(pthread_getspecific(detach_key) == nullptr);
        {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 0);
            assert(mock_attached && detach_calls == 0);
        }
        assert(mock_attached && detach_calls == 0);
        assert(daemon_attach_calls == 1 && get_env_calls == 2);
    }
    assert(!mock_attached && detach_calls == 1);
    return nullptr;
}

static void *rejected_nested_fallback_thread(void *arg) {
    reject_tls_value = true;
    return nested_fallback_thread(arg);
}

// The cleanup attribute must release fallback ownership during C++ unwinding,
// while a cached attachment remains owned by the pthread TLS destructor.
static void *unwinding_thread(void *) {
    mock_attached = false;
    const bool cached = detach_key_ready && !reject_tls_value;
    bool caught = false;
    try {
        ATTACH_JNI();
        assert(env == thread_env && mock_attached);
        assert(_jni.require_release == (cached ? 0 : 1));
        assert(pthread_getspecific(detach_key) == (cached ? thread_env : nullptr));
        throw 42;
    } catch (int value) {
        assert(value == 42);
        caught = true;
        assert(mock_attached == cached);
        assert(detach_calls == (cached ? 0 : 1));
    }
    assert(caught && get_env_calls == 1 && daemon_attach_calls == 1);
    assert(pthread_getspecific(detach_key) == (cached ? thread_env : nullptr));
    return nullptr;
}

static void *nested_caught_exception_thread(void *) {
    mock_attached = false;
    const bool cached = detach_key_ready && !reject_tls_value;
    {
        ATTACH_JNI();
        assert(env == thread_env && mock_attached);
        assert(_jni.require_release == (cached ? 0 : 1));
        bool caught = false;
        try {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 0);
            throw 73;
        } catch (int value) {
            assert(value == 73);
            caught = true;
            assert(mock_attached && detach_calls == 0);
        }
        assert(caught && mock_attached && detach_calls == 0);
        {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 0);
        }
        assert(mock_attached && detach_calls == 0);
        assert(pthread_getspecific(detach_key) == (cached ? thread_env : nullptr));
    }
    assert(mock_attached == cached);
    assert(detach_calls == (cached ? 0 : 1));
    assert(get_env_calls == 3 && daemon_attach_calls == 1);
    return nullptr;
}

static void *rejected_nested_caught_exception_thread(void *arg) {
    reject_tls_value = true;
    return nested_caught_exception_thread(arg);
}

static int return_from_attached_scope() {
    ATTACH_JNI();
    assert(env == thread_env && mock_attached);
    return 73;
}

static void *early_return_thread(void *) {
    mock_attached = false;
    const bool cached = detach_key_ready && !reject_tls_value;
    assert(return_from_attached_scope() == 73);
    assert(mock_attached == cached);
    assert(detach_calls == (cached ? 0 : 1));
    assert(pthread_getspecific(detach_key) == (cached ? thread_env : nullptr));
    assert(get_env_calls == 1 && daemon_attach_calls == 1);
    return nullptr;
}

static void *nested_early_return_thread(void *) {
    mock_attached = false;
    const bool cached = detach_key_ready && !reject_tls_value;
    {
        ATTACH_JNI();
        assert(env == thread_env && mock_attached);
        assert(_jni.require_release == (cached ? 0 : 1));
        assert(return_from_attached_scope() == 73);
        assert(mock_attached && detach_calls == 0);
        assert(pthread_getspecific(detach_key) == (cached ? thread_env : nullptr));
        assert(return_from_attached_scope() == 73);
        assert(mock_attached && detach_calls == 0);
        assert(get_env_calls == 3 && daemon_attach_calls == 1);
    }
    assert(mock_attached == cached);
    assert(detach_calls == (cached ? 0 : 1));
    return nullptr;
}

static void *rejected_nested_early_return_thread(void *arg) {
    reject_tls_value = true;
    return nested_early_return_thread(arg);
}

static std::atomic<bool> cancellation_scope_ready;

static void *canceled_attachment_scope_thread(void *) {
    mock_attached = false;
    ATTACH_JNI();
    assert(env == thread_env && mock_attached);
    assert(_jni.require_release == (detach_key_ready ? 0 : 1));
    assert(pthread_getspecific(detach_key) == (detach_key_ready ? thread_env : nullptr));
    cancellation_scope_ready.store(true, std::memory_order_release);
    const timespec delay{0, 1000000};
    while (true) {
        nanosleep(&delay, nullptr);
    }
}

static void verify_canceled_attachment_scope(bool cache_attachment) {
    reset_counts();
    detach_key_ready = cache_attachment;
    reject_tls_value = false;
    cancellation_scope_ready.store(false, std::memory_order_relaxed);
    pthread_t thread;
    assert(pthread_create(&thread, nullptr, canceled_attachment_scope_thread, nullptr) == 0);
    while (!cancellation_scope_ready.load(std::memory_order_acquire)) {
        sched_yield();
    }
    assert(pthread_cancel(thread) == 0);
    void *result = nullptr;
    assert(pthread_join(thread, &result) == 0);
    assert(result == PTHREAD_CANCELED);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);
    assert(normal_attach_calls == 0);
}

static void *rejected_early_return_thread(void *arg) {
    reject_tls_value = true;
    return early_return_thread(arg);
}

static void *rejected_unwinding_thread(void *arg) {
    reject_tls_value = true;
    return unwinding_thread(arg);
}

// A failed TLS write is local to that attachment, not a permanent cache failure.
// Once the next write succeeds, ownership must move back to the TLS destructor.
static void *tls_recovery_thread(void *) {
    mock_attached = false;
    reject_tls_value = true;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 1);
        assert(pthread_getspecific(detach_key) == nullptr);
    }
    assert(!mock_attached && detach_calls == 1);
    reject_tls_value = false;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
        assert(mock_attached && detach_calls == 1);
        assert(pthread_getspecific(detach_key) == thread_env);
    }
    // Even if later writes would fail, an already attached thread is borrowed;
    // it must not attempt a new TLS write or become scope-owned again.
    reject_tls_value = true;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == thread_env);
    }
    assert(mock_attached && detach_calls == 1);
    assert(get_env_calls == 3 && daemon_attach_calls == 2);
    return nullptr;
}

static void *tls_recovery_inside_fallback_thread(void *) {
    mock_attached = false;
    reject_tls_value = true;
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 1);
        assert(pthread_getspecific(detach_key) == nullptr);
        reject_tls_value = false;
        {
            ATTACH_JNI();
            assert(env == thread_env && _jni.require_release == 0);
            assert(pthread_getspecific(detach_key) == nullptr);
        }
        assert(mock_attached && detach_calls == 0);
        assert(pthread_getspecific(detach_key) == nullptr);
    }
    assert(!mock_attached && detach_calls == 1);
    {
        ATTACH_JNI();
        assert(env == thread_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == thread_env);
    }
    assert(mock_attached && detach_calls == 1);
    assert(get_env_calls == 3 && daemon_attach_calls == 2);
    return nullptr;
}

static void run_thread(void *(*body)(void *)) {
    pthread_t thread;
    assert(pthread_create(&thread, nullptr, body, nullptr) == 0);
    assert(pthread_join(thread, nullptr) == 0);
    assert(normal_attach_calls == 0);
}

// Keep both cached attachments alive together, then let one thread exit.
// The survivor must retain its own TLS entry and borrow its existing attachment.
static pthread_barrier_t both_attached;
static pthread_barrier_t survivor_release;

static void cross_barrier(pthread_barrier_t *barrier) {
    const int result = pthread_barrier_wait(barrier);
    assert(result == 0 || result == PTHREAD_BARRIER_SERIAL_THREAD);
}

static void *concurrent_cached_thread(void *survives) {
    // Distinct live JNIEnv objects catch accidental cross-thread pointer reuse;
    // one shared mock pointer would make such a bug invisible.
    JNIEnv local_env{};
    thread_env_override = &local_env;
    mock_attached = false;
    {
        ATTACH_JNI();
        assert(env == &local_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == &local_env);
    }
    cross_barrier(&both_attached);
    if (survives != nullptr) {
        cross_barrier(&survivor_release);
        assert(mock_attached && detach_calls == 1);
        assert(pthread_getspecific(detach_key) == &local_env);
        {
            ATTACH_JNI();
            assert(env == &local_env && _jni.require_release == 0);
        }
        assert(mock_attached && detach_calls == 1);
    }
    return nullptr;
}

static void verify_concurrent_cached_ownership() {
    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    assert(pthread_barrier_init(&both_attached, nullptr, 3) == 0);
    assert(pthread_barrier_init(&survivor_release, nullptr, 2) == 0);
    pthread_t first, survivor;
    int survivor_marker = 1;
    assert(pthread_create(&first, nullptr, concurrent_cached_thread, nullptr) == 0);
    assert(pthread_create(&survivor, nullptr, concurrent_cached_thread, &survivor_marker) == 0);
    cross_barrier(&both_attached);
    assert(pthread_join(first, nullptr) == 0);
    assert(get_env_calls == 2 && daemon_attach_calls == 2 && detach_calls == 1);
    cross_barrier(&survivor_release);
    assert(pthread_join(survivor, nullptr) == 0);
    assert(get_env_calls == 3 && daemon_attach_calls == 2 && detach_calls == 2);
    assert(normal_attach_calls == 0);
    assert(pthread_barrier_destroy(&both_attached) == 0);
    assert(pthread_barrier_destroy(&survivor_release) == 0);
}

// A JVM-owned attachment must remain borrowed while another native-owned
// thread exits and runs the shared TLS destructor. Use distinct live JNIEnv
// objects and barriers, not timing assumptions, to expose ownership crossover.
static void *concurrent_borrowed_survivor(void *) {
    JNIEnv local_env{};
    thread_env_override = &local_env;
    mock_attached = true;
    {
        ATTACH_JNI();
        assert(env == &local_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == nullptr);
    }
    cross_barrier(&both_attached);
    cross_barrier(&survivor_release);
    assert(mock_attached && detach_calls == 1);
    {
        ATTACH_JNI();
        assert(env == &local_env && _jni.require_release == 0);
        assert(pthread_getspecific(detach_key) == nullptr);
    }
    assert(mock_attached && detach_calls == 1);
    return nullptr;
}

static void verify_concurrent_mixed_ownership() {
    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    assert(pthread_barrier_init(&both_attached, nullptr, 3) == 0);
    assert(pthread_barrier_init(&survivor_release, nullptr, 2) == 0);
    pthread_t native_owned, borrowed;
    assert(pthread_create(&native_owned, nullptr, concurrent_cached_thread, nullptr) == 0);
    assert(pthread_create(&borrowed, nullptr, concurrent_borrowed_survivor, nullptr) == 0);
    cross_barrier(&both_attached);
    assert(pthread_join(native_owned, nullptr) == 0);
    assert(get_env_calls == 2 && daemon_attach_calls == 1 && detach_calls == 1);
    cross_barrier(&survivor_release);
    assert(pthread_join(borrowed, nullptr) == 0);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);
    assert(normal_attach_calls == 0);
    assert(pthread_barrier_destroy(&both_attached) == 0);
    assert(pthread_barrier_destroy(&survivor_release) == 0);
}

// One thread's TLS write failure must not change another thread's cached
// ownership. Keep the fallback scope alive until both attachments exist; join
// it before allowing the cached survivor to re-enter JNI.
static void *concurrent_fallback_thread(void *) {
    JNIEnv local_env{};
    thread_env_override = &local_env;
    mock_attached = false;
    reject_tls_value = true;
    {
        ATTACH_JNI();
        assert(env == &local_env && _jni.require_release == 1);
        assert(mock_attached && pthread_getspecific(detach_key) == nullptr);
        cross_barrier(&both_attached);
    }
    assert(!mock_attached);
    assert(pthread_getspecific(detach_key) == nullptr);
    return nullptr;
}

static void verify_concurrent_tls_failure_isolation() {
    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    assert(pthread_barrier_init(&both_attached, nullptr, 3) == 0);
    assert(pthread_barrier_init(&survivor_release, nullptr, 2) == 0);
    pthread_t fallback, cached;
    int survivor_marker = 1;
    assert(pthread_create(&fallback, nullptr, concurrent_fallback_thread, nullptr) == 0);
    assert(pthread_create(&cached, nullptr, concurrent_cached_thread, &survivor_marker) == 0);
    cross_barrier(&both_attached);
    assert(pthread_join(fallback, nullptr) == 0);
    assert(get_env_calls == 2 && daemon_attach_calls == 2 && detach_calls == 1);
    cross_barrier(&survivor_release);
    assert(pthread_join(cached, nullptr) == 0);
    assert(get_env_calls == 3 && daemon_attach_calls == 2 && detach_calls == 2);
    assert(normal_attach_calls == 0);
    assert(pthread_barrier_destroy(&both_attached) == 0);
    assert(pthread_barrier_destroy(&survivor_release) == 0);
}

// The current helper deliberately aborts when daemon attachment fails. Isolate
// that fatal branch in a child, disable core dumps, and distinguish SIGABRT
// from an assertion failure in the mock (which exits with a separate code).
static jint JNICALL reject_daemon_attach(JavaVM *, void **value, void *args) {
    if (get_env_calls != 1 || mock_attached || args != nullptr ||
        normal_attach_calls != 0 || detach_calls != 0) {
        _exit(90);
    }
    *value = nullptr;
    return JNI_ERR;
}

static void verify_failed_attachment_aborts(JavaVM *vm) {
    const pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        const rlimit no_core{0, 0};
        if (setrlimit(RLIMIT_CORE, &no_core) != 0) _exit(91);
        if (std::signal(SIGABRT, SIG_DFL) == SIG_ERR) _exit(92);
        reset_counts();
        mock_attached = false;
        JNIInvokeInterface_ failing_methods = *vm->functions;
        failing_methods.AttachCurrentThreadAsDaemon = reject_daemon_attach;
        JavaVM failing_vm{&failing_methods};
        global_vm = &failing_vm;
        {
            ATTACH_JNI();
            // Returning an unusable JNIEnv instead of aborting is a failure.
            _exit(93);
        }
    }
    int status = 0;
    assert(waitpid(child, &status, 0) == child);
    assert(WIFSIGNALED(status) && WTERMSIG(status) == SIGABRT);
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
    run_thread(nested_cached_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = false;
    run_thread(fallback_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 2 && detach_calls == 2);

    reset_counts();
    detach_key_ready = true;
    run_thread(rejected_fallback_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 2 && detach_calls == 2);

    reset_counts();
    reject_tls_value = false;
    detach_key_ready = false;
    run_thread(nested_fallback_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    run_thread(rejected_nested_fallback_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    run_thread(unwinding_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = false;
    run_thread(unwinding_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    run_thread(rejected_unwinding_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    run_thread(tls_recovery_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 2 && detach_calls == 2);

    reset_counts();
    detach_key_ready = false;
    reject_tls_value = false;
    run_thread(nested_borrowed_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 0 && detach_calls == 0);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = true;
    run_thread(nested_borrowed_thread);
    assert(get_env_calls == 2 && daemon_attach_calls == 0 && detach_calls == 0);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    run_thread(early_return_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = false;
    run_thread(early_return_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    run_thread(rejected_early_return_thread);
    assert(get_env_calls == 1 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    run_thread(nested_caught_exception_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = false;
    run_thread(nested_caught_exception_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    run_thread(rejected_nested_caught_exception_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    run_thread(tls_recovery_inside_fallback_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 2 && detach_calls == 2);

    reset_counts();
    detach_key_ready = true;
    reject_tls_value = false;
    run_thread(nested_early_return_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = false;
    run_thread(nested_early_return_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    reset_counts();
    detach_key_ready = true;
    run_thread(rejected_nested_early_return_thread);
    assert(get_env_calls == 3 && daemon_attach_calls == 1 && detach_calls == 1);

    verify_concurrent_cached_ownership();
    verify_concurrent_mixed_ownership();
    verify_concurrent_tls_failure_isolation();
    verify_canceled_attachment_scope(false);
    verify_canceled_attachment_scope(true);
    verify_failed_attachment_aborts(&vm);

    assert(pthread_key_delete(detach_key) == 0);
    std::puts("JNI daemon-thread lifetime: 29 cases passed (mock VM, host pthreads; isolated abort)");
}
