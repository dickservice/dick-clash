#include <cassert>
#include <cstring>
#include <initializer_list>
#include <pthread.h>

static int key_create_calls;

static int track_key_creation(pthread_key_t *key, void (*destructor)(void *)) {
    ++key_create_calls;
    return pthread_key_create(key, destructor);
}

#define pthread_key_create track_key_creation
#include "../../core/src/main/cpp/jni_helper.cpp"
#undef pthread_key_create

enum class FailureStage {
    none,
    initial_exception,
    find_class_null,
    find_class_null_exception,
    find_class_exception,
    global_ref_null,
    global_ref_null_exception,
    global_ref_exception,
    new_method_null,
    new_method_null_exception,
    new_method_exception,
    bytes_method_null,
    bytes_method_null_exception,
    bytes_method_exception,
};

static FailureStage stage;
static bool pending_exception;
static int exception_check_calls;
static int find_class_calls;
static int new_global_calls;
static int delete_local_calls;
static int delete_global_calls;
static int get_method_calls;
static int operation_order;
static int global_ref_order;
static int local_delete_order;
static int global_delete_order;
static int exception_check_order[8];

static int local_class_token;
static int global_class_token;
static int retry_global_class_token;
static jclass attempt_global_class;
static int new_method_token;
static int bytes_method_token;

static jboolean JNICALL exception_check(JNIEnv *) {
    ++exception_check_calls;
    assert(exception_check_calls < static_cast<int>(sizeof(exception_check_order) /
                                                   sizeof(exception_check_order[0])));
    exception_check_order[exception_check_calls] = ++operation_order;
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static jclass JNICALL mock_find_class(JNIEnv *, const char *name) {
    assert(std::strcmp(name, "java/lang/String") == 0);
    ++find_class_calls;
    if (stage == FailureStage::find_class_null ||
        stage == FailureStage::find_class_null_exception) {
        pending_exception = stage == FailureStage::find_class_null_exception;
        return nullptr;
    }
    if (stage == FailureStage::find_class_exception) {
        pending_exception = true;
    }
    return reinterpret_cast<jclass>(&local_class_token);
}

static jobject JNICALL new_global_ref(JNIEnv *, jobject value) {
    assert(value == reinterpret_cast<jobject>(&local_class_token));
    ++new_global_calls;
    global_ref_order = ++operation_order;
    if (stage == FailureStage::global_ref_null ||
        stage == FailureStage::global_ref_null_exception) {
        pending_exception = stage == FailureStage::global_ref_null_exception;
        return nullptr;
    }
    if (stage == FailureStage::global_ref_exception) {
        pending_exception = true;
    }
    return reinterpret_cast<jobject>(attempt_global_class);
}

static void JNICALL delete_local_ref(JNIEnv *, jobject value) {
    assert(value == reinterpret_cast<jobject>(&local_class_token));
    ++delete_local_calls;
    local_delete_order = ++operation_order;
}

static void JNICALL delete_global_ref(JNIEnv *, jobject value) {
    assert(value == reinterpret_cast<jobject>(attempt_global_class));
    // A failed retry owns its newly acquired reference, never the published one.
    assert(c_string == nullptr || value != reinterpret_cast<jobject>(c_string));
    ++delete_global_calls;
    global_delete_order = ++operation_order;
}

static jmethodID JNICALL get_method_id(JNIEnv *, jclass clazz, const char *name,
                                       const char *signature) {
    assert(clazz == attempt_global_class);
    assert(std::strcmp(signature, name[0] == '<' ? "([B)V" : "()[B") == 0);
    ++get_method_calls;
    if (std::strcmp(name, "<init>") == 0) {
        assert(get_method_calls == 1);
        if (stage == FailureStage::new_method_null ||
            stage == FailureStage::new_method_null_exception) {
            pending_exception = stage == FailureStage::new_method_null_exception;
            return nullptr;
        }
        if (stage == FailureStage::new_method_exception) {
            pending_exception = true;
        }
        return reinterpret_cast<jmethodID>(&new_method_token);
    }
    assert(std::strcmp(name, "getBytes") == 0);
    assert(get_method_calls == 2);
    if (stage == FailureStage::bytes_method_null ||
        stage == FailureStage::bytes_method_null_exception) {
        pending_exception = stage == FailureStage::bytes_method_null_exception;
        return nullptr;
    }
    if (stage == FailureStage::bytes_method_exception) {
        pending_exception = true;
    }
    return reinterpret_cast<jmethodID>(&bytes_method_token);
}

static void reset(FailureStage next) {
    stage = next;
    attempt_global_class = c_string == nullptr
        ? reinterpret_cast<jclass>(&global_class_token)
        : reinterpret_cast<jclass>(&retry_global_class_token);
    pending_exception = false;
    exception_check_calls = 0;
    find_class_calls = 0;
    new_global_calls = 0;
    delete_local_calls = 0;
    delete_global_calls = 0;
    get_method_calls = 0;
    operation_order = 0;
    global_ref_order = 0;
    local_delete_order = 0;
    global_delete_order = 0;
    std::memset(exception_check_order, 0, sizeof(exception_check_order));
}

static void expect_failure(FailureStage next, int expected_find, int expected_global,
                           int expected_local_delete, int expected_global_delete,
                           int expected_method_calls, bool expected_exception) {
    reset(next);
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = exception_check;
    methods.FindClass = mock_find_class;
    methods.NewGlobalRef = new_global_ref;
    methods.DeleteLocalRef = delete_local_ref;
    methods.DeleteGlobalRef = delete_global_ref;
    methods.GetMethodID = get_method_id;
    JNIEnv env{&methods};

    JNIInvokeInterface_ vm_methods{};
    JavaVM vm{&vm_methods};

    const auto previous_key_create_calls = key_create_calls;
    const auto previous_vm = global_vm;
    const auto previous_class = c_string;
    const auto previous_new_method = m_new_string;
    const auto previous_bytes_method = m_get_bytes;
    const auto previous_key_ready = detach_key_ready;
    const auto previous_key = detach_key;
    initialize_jni(&vm, &env);
    // A failed attempt must neither publish partial state nor invalidate an
    // earlier successful initialization (including its thread cleanup key).
    assert(key_create_calls == previous_key_create_calls);
    assert(jni_initialized() == (previous_vm != nullptr));
    assert(global_vm == previous_vm);
    assert(c_string == previous_class);
    assert(m_new_string == previous_new_method);
    assert(m_get_bytes == previous_bytes_method);
    assert(detach_key_ready == previous_key_ready);
    assert(detach_key == previous_key);
    assert(find_class_calls == expected_find);
    assert(new_global_calls == expected_global);
    assert(delete_local_calls == expected_local_delete);
    assert(delete_global_calls == expected_global_delete);
    assert(get_method_calls == expected_method_calls);
    assert(pending_exception == expected_exception);
    int expected_exception_checks;
    switch (next) {
    case FailureStage::find_class_null:
    case FailureStage::find_class_null_exception:
        expected_exception_checks = 1;
        break;
    case FailureStage::find_class_exception:
        expected_exception_checks = 2;
        break;
    case FailureStage::global_ref_null:
    case FailureStage::global_ref_null_exception:
        expected_exception_checks = 2;
        break;
    case FailureStage::global_ref_exception:
        expected_exception_checks = 3;
        break;
    case FailureStage::new_method_null:
    case FailureStage::new_method_null_exception:
        expected_exception_checks = 3;
        break;
    case FailureStage::new_method_exception:
        expected_exception_checks = 4;
        break;
    case FailureStage::bytes_method_null:
    case FailureStage::bytes_method_null_exception:
        expected_exception_checks = 4;
        break;
    case FailureStage::bytes_method_exception:
        expected_exception_checks = 5;
        break;
    default:
        assert(false);
        return;
    }
    assert(exception_check_calls == expected_exception_checks);
    if (next == FailureStage::find_class_exception) {
        assert(local_delete_order > exception_check_order[2]);
    }
    if (expected_global_delete == 1) {
        assert(global_delete_order > exception_check_order[expected_exception_checks]);
    }
    if (expected_global == 1) {
        assert(global_ref_order < local_delete_order);
        if (expected_exception_checks >= 3) {
            assert(local_delete_order < exception_check_order[3]);
        }
    }
}

// Null inputs must short-circuit before even consulting the supplied JNI
// table, regardless of exception state or an earlier successful initialization.
static void expect_guarded_inputs() {
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = exception_check;
    JNIEnv env{&methods};
    JNIInvokeInterface_ vm_methods{};
    JavaVM vm{&vm_methods};
    const auto previous_key_create_calls = key_create_calls;
    const auto previous_vm = global_vm;
    const auto previous_class = c_string;
    const auto previous_new = m_new_string;
    const auto previous_bytes = m_get_bytes;
    const auto previous_ready = detach_key_ready;
    const auto previous_key = detach_key;
    for (bool exception : {false, true}) {
        reset(FailureStage::none);
        pending_exception = exception;
        initialize_jni(nullptr, &env);
        initialize_jni(&vm, nullptr);
        initialize_jni(nullptr, nullptr);
        assert(exception_check_calls == 0);
        assert(pending_exception == exception);
        assert(find_class_calls == 0 && new_global_calls == 0);
        assert(delete_local_calls == 0 && delete_global_calls == 0);
        assert(get_method_calls == 0);
        assert(global_vm == previous_vm && c_string == previous_class);
        assert(m_new_string == previous_new && m_get_bytes == previous_bytes);
        assert(detach_key_ready == previous_ready && detach_key == previous_key);
        assert(key_create_calls == previous_key_create_calls);
        assert(jni_initialized() == (previous_vm != nullptr));
    }
}

static void expect_pending_exception_after_success() {
    reset(FailureStage::initial_exception);
    pending_exception = true;
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = exception_check;
    JNIEnv env{&methods};
    JNIInvokeInterface_ vm_methods{};
    JavaVM replacement_vm{&vm_methods};
    const auto previous_key_create_calls = key_create_calls;
    const auto previous_vm = global_vm;
    const auto previous_class = c_string;
    const auto previous_new = m_new_string;
    const auto previous_bytes = m_get_bytes;
    const auto previous_ready = detach_key_ready;
    const auto previous_key = detach_key;
    assert(jni_initialized());
    initialize_jni(&replacement_vm, &env);
    assert(exception_check_calls == 1 && pending_exception);
    assert(find_class_calls == 0 && new_global_calls == 0);
    assert(delete_local_calls == 0 && delete_global_calls == 0);
    assert(get_method_calls == 0);
    assert(global_vm == previous_vm && c_string == previous_class);
    assert(m_new_string == previous_new && m_get_bytes == previous_bytes);
    assert(detach_key_ready == previous_ready && detach_key == previous_key);
    assert(jni_initialized());
    assert(key_create_calls == previous_key_create_calls);
}

int main() {
    expect_guarded_inputs();
    reset(FailureStage::initial_exception);
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = exception_check;
    JNIEnv env{&methods};
    JNIInvokeInterface_ vm_methods{};
    JavaVM vm{&vm_methods};

    pending_exception = true;
    initialize_jni(&vm, &env);
    assert(!jni_initialized());
    assert(key_create_calls == 0);
    assert(exception_check_calls == 1);
    assert(find_class_calls == 0);

    initialize_jni(nullptr, &env);
    initialize_jni(&vm, nullptr);
    assert(find_class_calls == 0);

    // JNI lookup/allocation failure may return null AND leave an exception.
    // Preserve that exception without releasing a nonexistent result.
    expect_failure(FailureStage::find_class_null, 1, 0, 0, 0, 0, false);
    expect_failure(FailureStage::find_class_null_exception, 1, 0, 0, 0, 0, true);
    expect_failure(FailureStage::find_class_exception, 1, 0, 1, 0, 0, true);
    expect_failure(FailureStage::global_ref_null, 1, 1, 1, 0, 0, false);
    expect_failure(FailureStage::global_ref_null_exception, 1, 1, 1, 0, 0, true);
    expect_failure(FailureStage::global_ref_exception, 1, 1, 1, 1, 0, true);
    expect_failure(FailureStage::new_method_null, 1, 1, 1, 1, 1, false);
    expect_failure(FailureStage::new_method_null_exception, 1, 1, 1, 1, 1, true);
    expect_failure(FailureStage::new_method_exception, 1, 1, 1, 1, 1, true);
    expect_failure(FailureStage::bytes_method_null, 1, 1, 1, 1, 2, false);
    expect_failure(FailureStage::bytes_method_null_exception, 1, 1, 1, 1, 2, true);
    expect_failure(FailureStage::bytes_method_exception, 1, 1, 1, 1, 2, true);

    // Simulate the caller clearing the last exception and retrying. Earlier
    // failures must not poison a later complete initialization in this process.
    reset(FailureStage::none);
    methods.FindClass = mock_find_class;
    methods.NewGlobalRef = new_global_ref;
    methods.DeleteLocalRef = delete_local_ref;
    methods.DeleteGlobalRef = delete_global_ref;
    methods.GetMethodID = get_method_id;
    initialize_jni(&vm, &env);
    assert(jni_initialized());
    assert(global_vm == &vm);
    assert(c_string == reinterpret_cast<jclass>(&global_class_token));
    assert(m_new_string == reinterpret_cast<jmethodID>(&new_method_token));
    assert(m_get_bytes == reinterpret_cast<jmethodID>(&bytes_method_token));
    assert(detach_key_ready);
    assert(key_create_calls == 1);
    assert(find_class_calls == 1);
    assert(new_global_calls == 1);
    assert(delete_local_calls == 1);
    assert(delete_global_calls == 0);
    assert(get_method_calls == 2);
    assert(exception_check_calls == 5);
    assert(!pending_exception);

    // Repeat the acquisition failure matrix after success. These attempts use
    // a different VM object and must clean up only their own temporary refs,
    // preserving the working VM/handles/key. This is not a successful second
    // initialization or a claim that initialize_jni is generally idempotent.
    expect_failure(FailureStage::find_class_null, 1, 0, 0, 0, 0, false);
    expect_failure(FailureStage::find_class_null_exception, 1, 0, 0, 0, 0, true);
    expect_failure(FailureStage::find_class_exception, 1, 0, 1, 0, 0, true);
    expect_failure(FailureStage::global_ref_null, 1, 1, 1, 0, 0, false);
    expect_failure(FailureStage::global_ref_null_exception, 1, 1, 1, 0, 0, true);
    expect_failure(FailureStage::global_ref_exception, 1, 1, 1, 1, 0, true);
    expect_failure(FailureStage::new_method_null, 1, 1, 1, 1, 1, false);
    expect_failure(FailureStage::new_method_null_exception, 1, 1, 1, 1, 1, true);
    expect_failure(FailureStage::new_method_exception, 1, 1, 1, 1, 1, true);
    expect_failure(FailureStage::bytes_method_null, 1, 1, 1, 1, 2, false);
    expect_failure(FailureStage::bytes_method_null_exception, 1, 1, 1, 1, 2, true);
    expect_failure(FailureStage::bytes_method_exception, 1, 1, 1, 1, 2, true);
    expect_guarded_inputs();
    expect_pending_exception_after_success();
    assert(global_vm == &vm);
    assert(jni_initialized());
    assert(key_create_calls == 1);
    // Only test teardown: no attached workers exist and production has no
    // shutdown API. Release the real host TLS key acquired by the success case.
    assert(pthread_key_delete(detach_key) == 0);
}
