#include <cassert>
#include <cerrno>
#include <cstring>
#include <jni.h>
#include <pthread.h>

static int key_create_calls;
static int key_store_calls;

static int count_key_store(pthread_key_t, const void *) {
    ++key_store_calls;
    return EINVAL;
}

static int reject_detach_key_creation(pthread_key_t *, void (*)(void *)) {
    ++key_create_calls;
    return EAGAIN;
}

#define pthread_key_create reject_detach_key_creation
#define pthread_setspecific count_key_store
#include "../../core/src/main/cpp/jni_helper.cpp"
#undef pthread_setspecific
#undef pthread_key_create

static bool pending_exception;
static int local_class_token;
static int global_class_token;
static int new_string_method_token;
static int get_bytes_method_token;

static jboolean JNICALL exception_check(JNIEnv *) {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static jclass JNICALL mock_find_class(JNIEnv *, const char *name) {
    assert(std::strcmp(name, "java/lang/String") == 0);
    return reinterpret_cast<jclass>(&local_class_token);
}

static jobject JNICALL new_global_ref(JNIEnv *, jobject value) {
    assert(value == reinterpret_cast<jobject>(&local_class_token));
    return reinterpret_cast<jobject>(&global_class_token);
}

static void JNICALL delete_local_ref(JNIEnv *, jobject value) {
    assert(value == reinterpret_cast<jobject>(&local_class_token));
}

static jmethodID JNICALL get_method_id(JNIEnv *, jclass clazz, const char *name,
                                       const char *signature) {
    assert(clazz == reinterpret_cast<jclass>(&global_class_token));
    if (std::strcmp(name, "<init>") == 0) {
        assert(std::strcmp(signature, "([B)V") == 0);
        return reinterpret_cast<jmethodID>(&new_string_method_token);
    }
    assert(std::strcmp(name, "getBytes") == 0);
    assert(std::strcmp(signature, "()[B") == 0);
    return reinterpret_cast<jmethodID>(&get_bytes_method_token);
}

static thread_local bool mock_attached;
static JNIEnv *worker_env;
static int get_env_calls;
static int daemon_attach_calls;
static int detach_calls;

static jint JNICALL get_env(JavaVM *, void **value, jint version) {
    assert(version == JNI_VERSION_1_6);
    ++get_env_calls;
    *value = mock_attached ? worker_env : nullptr;
    return mock_attached ? JNI_OK : JNI_EDETACHED;
}

static jint JNICALL attach_daemon(JavaVM *, void **value, void *args) {
    assert(!mock_attached && args == nullptr);
    ++daemon_attach_calls;
    mock_attached = true;
    *value = worker_env;
    return JNI_OK;
}

static jint JNICALL attach_normal(JavaVM *, void **, void *) {
    assert(false && "JNI helper must use daemon attachment");
    return JNI_ERR;
}

static jint JNICALL detach(JavaVM *) {
    assert(mock_attached);
    ++detach_calls;
    mock_attached = false;
    return JNI_OK;
}

static void *exercise_fallback_attachment(void *) {
    assert(!mock_attached);
    {
        ATTACH_JNI();
        assert(env == worker_env);
        assert(_jni.require_release == 1);
        assert(mock_attached);
        // Synchronous re-entry borrows the outer fallback attachment even
        // though initialize_jni could not create the TLS ownership key.
        {
            ATTACH_JNI();
            assert(env == worker_env && _jni.require_release == 0);
        }
        assert(mock_attached);
        assert(daemon_attach_calls == 1 && detach_calls == 0);
    }
    assert(!mock_attached);
    assert(daemon_attach_calls == 1 && detach_calls == 1);
    // A later scope on this same still-live thread must reacquire ownership;
    // no stale TLS marker may make it borrow the now-detached attachment.
    {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 1);
        assert(mock_attached);
        assert(daemon_attach_calls == 2 && detach_calls == 1);
    }
    assert(!mock_attached);
    assert(detach_calls == 2);
    return nullptr;
}

// Initialization may fail to allocate a TLS key even when the caller's JVM
// already owns this worker. That failure must not turn borrowed scopes into
// owned ones, including synchronous re-entry and a later independent scope.
static void *exercise_borrowed_attachment(void *) {
    mock_attached = true;
    {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 0);
        {
            ATTACH_JNI();
            assert(env == worker_env && _jni.require_release == 0);
        }
        assert(mock_attached);
    }
    assert(mock_attached);
    {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 0);
    }
    assert(mock_attached);
    return nullptr;
}

// With no TLS key, exception unwinding must release only the owning outer
// scope. An inner borrowed scope must not detach the VM before outer cleanup.
static void *exercise_unwinding_fallback(void *) {
    assert(!mock_attached);
    try {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 1);
        try {
            ATTACH_JNI();
            assert(env == worker_env && _jni.require_release == 0);
            throw 17;
        } catch (int value) {
            assert(value == 17);
            assert(mock_attached);
            assert(daemon_attach_calls == 1 && detach_calls == 0);
        }
        throw 29;
    } catch (int value) {
        assert(value == 29);
        assert(!mock_attached);
        assert(daemon_attach_calls == 1 && detach_calls == 1);
    }
    // Unwinding cannot leave a marker that lends a detached attachment.
    {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 1);
        assert(mock_attached);
        assert(daemon_attach_calls == 2 && detach_calls == 1);
    }
    assert(!mock_attached);
    assert(detach_calls == 2);
    return nullptr;
}

// A JVM-owned attachment must survive nested exception cleanup even without
// a TLS key. If the JVM later detaches that same live thread, the next scope
// must acquire its own attachment instead of retaining borrowed ownership.
static void *exercise_borrowed_unwind_then_owned(void *) {
    mock_attached = true;
    try {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 0);
        {
            ATTACH_JNI();
            assert(env == worker_env && _jni.require_release == 0);
            throw 41;
        }
    } catch (int value) {
        assert(value == 41);
        assert(mock_attached);
        assert(get_env_calls == 2);
        assert(daemon_attach_calls == 0 && detach_calls == 0);
    }
    // Simulate external JVM ownership ending, not helper-owned cleanup.
    mock_attached = false;
    {
        ATTACH_JNI();
        assert(env == worker_env && _jni.require_release == 1);
        assert(mock_attached);
        assert(daemon_attach_calls == 1 && detach_calls == 0);
    }
    assert(!mock_attached);
    assert(detach_calls == 1);
    return nullptr;
}

int main() {
    JNINativeInterface_ env_methods{};
    env_methods.ExceptionCheck = exception_check;
    env_methods.FindClass = mock_find_class;
    env_methods.NewGlobalRef = new_global_ref;
    env_methods.DeleteLocalRef = delete_local_ref;
    env_methods.GetMethodID = get_method_id;
    JNIEnv env{&env_methods};

    JNIInvokeInterface_ vm_methods{};
    vm_methods.GetEnv = get_env;
    vm_methods.AttachCurrentThreadAsDaemon = attach_daemon;
    vm_methods.AttachCurrentThread = attach_normal;
    vm_methods.DetachCurrentThread = detach;
    JavaVM vm{&vm_methods};
    worker_env = &env;

    initialize_jni(&vm, &env);
    assert(jni_initialized());
    assert(key_create_calls == 1);
    assert(!detach_key_ready);

    pthread_t worker{};
    assert(pthread_create(&worker, nullptr, exercise_fallback_attachment, nullptr) == 0);
    assert(pthread_join(worker, nullptr) == 0);
    // Joining must not add another detach after the two owning scopes closed.
    assert(get_env_calls == 3);
    assert(daemon_attach_calls == 2);
    assert(detach_calls == 2);

    get_env_calls = daemon_attach_calls = detach_calls = 0;
    assert(pthread_create(&worker, nullptr, exercise_borrowed_attachment, nullptr) == 0);
    assert(pthread_join(worker, nullptr) == 0);
    assert(get_env_calls == 3);
    assert(daemon_attach_calls == 0);
    assert(detach_calls == 0);
    assert(key_create_calls == 1);
    assert(!detach_key_ready);

    get_env_calls = daemon_attach_calls = detach_calls = 0;
    assert(pthread_create(&worker, nullptr, exercise_unwinding_fallback, nullptr) == 0);
    assert(pthread_join(worker, nullptr) == 0);
    assert(get_env_calls == 3);
    assert(daemon_attach_calls == 2);
    assert(detach_calls == 2);
    assert(key_create_calls == 1);
    assert(!detach_key_ready);

    get_env_calls = daemon_attach_calls = detach_calls = 0;
    assert(pthread_create(&worker, nullptr, exercise_borrowed_unwind_then_owned, nullptr) == 0);
    assert(pthread_join(worker, nullptr) == 0);
    assert(get_env_calls == 3);
    assert(daemon_attach_calls == 1);
    assert(detach_calls == 1);
    assert(key_create_calls == 1);
    assert(!detach_key_ready);
    assert(key_store_calls == 0);
}
