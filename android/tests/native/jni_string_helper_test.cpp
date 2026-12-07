#include <cassert>
#include <cstdarg>
#include <cstring>
#include <initializer_list>
#include <limits>
#include <string>
#include <vector>

// Synthetic lengths exercise jsize boundaries without huge allocations or
// reads. Only the implementation's unqualified strlen call is intercepted.
static bool override_length;
static size_t synthetic_length;
static size_t fixture_strlen(const char *input) {
    return override_length ? synthetic_length : std::strlen(input);
}
#define strlen fixture_strlen
#include "../../core/src/main/cpp/jni_helper.cpp"
#undef strlen

static bool pending_exception;
static bool array_ref_live;
static bool string_ref_live;
static bool fail_new_byte_array;
static bool fail_set_byte_array_region;
static bool fail_new_object;
static bool raise_failure_exception;
static bool return_reference_on_failure;
static int deleted_arrays;
static int deleted_strings;
static int new_byte_array_calls;
static int set_byte_array_region_calls;
static int new_object_calls;
static int new_string_utf_calls;
static int delete_local_calls;
static std::vector<char> copied;
static const char *expected_payload = "payload";

static const auto byte_array = reinterpret_cast<jbyteArray>(1);
static const auto result_string = reinterpret_cast<jstring>(2);

static jboolean JNICALL exception_check(JNIEnv *) {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static jbyteArray JNICALL new_byte_array(JNIEnv *, jsize length) {
    assert(length == static_cast<jsize>(override_length ? synthetic_length : std::strlen(expected_payload)));
    assert(!pending_exception && !array_ref_live && !string_ref_live);
    ++new_byte_array_calls;
    if (fail_new_byte_array) {
        pending_exception = raise_failure_exception;
        array_ref_live = return_reference_on_failure;
        return return_reference_on_failure ? byte_array : nullptr;
    }
    array_ref_live = true;
    return byte_array;
}

static void JNICALL set_byte_array_region(JNIEnv *, jbyteArray array, jsize start,
                                          jsize length, const jbyte *value) {
    assert(array == byte_array && start == 0);
    assert(array_ref_live && !pending_exception && !string_ref_live);
    assert(length == static_cast<jsize>(std::strlen(expected_payload)));
    assert(std::memcmp(value, expected_payload, static_cast<size_t>(length)) == 0);
    ++set_byte_array_region_calls;
    if (fail_set_byte_array_region) {
        pending_exception = true;
        return;
    }
    copied.assign(static_cast<size_t>(length) + 1, '\0');
    std::memcpy(copied.data(), value, static_cast<size_t>(length));
}

static jobject JNICALL new_object(JNIEnv *, jclass clazz, jmethodID method, va_list args) {
    assert(clazz == c_string && method == m_new_string);
    assert(va_arg(args, jbyteArray) == byte_array);
    // The byte array must remain a live local reference until the String
    // constructor returns, and construction cannot follow a failed copy.
    assert(array_ref_live && !pending_exception && !string_ref_live);
    assert(set_byte_array_region_calls == 1);
    ++new_object_calls;
    if (fail_new_object) {
        pending_exception = raise_failure_exception;
        string_ref_live = return_reference_on_failure;
        return return_reference_on_failure ? result_string : nullptr;
    }
    string_ref_live = true;
    return result_string;
}

static jstring JNICALL new_string_utf(JNIEnv *, const char *) {
    ++new_string_utf_calls;
    return nullptr;
}

static void JNICALL delete_local(JNIEnv *, jobject object) {
    assert(object == byte_array || object == result_string);
    ++delete_local_calls;
    if (object == byte_array) {
        assert(array_ref_live);
        array_ref_live = false;
        ++deleted_arrays;
    }
    if (object == result_string) {
        assert(string_ref_live && !array_ref_live);
        string_ref_live = false;
        ++deleted_strings;
    }
}

static void reset_state() {
    // Failed calls retain no locals; successful calls transfer exactly the
    // String local to the caller. Model that caller releasing it before the
    // next invocation, rather than silently discarding leaked array refs.
    assert(!array_ref_live);
    assert(string_ref_live == (new_object_calls == 1 && !fail_new_object));
    string_ref_live = false;
    override_length = false;
    synthetic_length = 0;
    expected_payload = "payload";
    pending_exception = false;
    fail_new_byte_array = false;
    fail_set_byte_array_region = false;
    fail_new_object = false;
    raise_failure_exception = true;
    return_reference_on_failure = false;
    deleted_arrays = deleted_strings = 0;
    new_byte_array_calls = 0;
    set_byte_array_region_calls = 0;
    new_object_calls = 0;
    new_string_utf_calls = 0;
    delete_local_calls = 0;
    copied.clear();
}

static bool describe_clears_exception;
static std::vector<char> exception_operations;

static jboolean JNICALL tracked_exception_check(JNIEnv *) {
    exception_operations.push_back('C');
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static void JNICALL tracked_exception_describe(JNIEnv *) {
    assert(pending_exception);
    exception_operations.push_back('D');
    if (describe_clears_exception) {
        pending_exception = false;
    }
}

static void JNICALL tracked_exception_clear(JNIEnv *) {
    exception_operations.push_back('X');
    pending_exception = false;
}

static void test_exception_cleanup() {
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = tracked_exception_check;
    methods.ExceptionDescribe = tracked_exception_describe;
    methods.ExceptionClear = tracked_exception_clear;
    JNIEnv env{&methods};
    for (bool describe_clears : {false, true}) {
        describe_clears_exception = describe_clears;
        pending_exception = false;
        exception_operations.clear();
        assert(!jni_clear_exception(&env));
        assert(exception_operations == std::vector<char>({'C'}));
        pending_exception = true;
        exception_operations.clear();
        assert(jni_clear_exception(&env));
        assert(!pending_exception);
        assert(exception_operations == std::vector<char>({'C', 'D', 'X'}));
        exception_operations.clear();
        assert(!jni_clear_exception(&env));
        assert(exception_operations == std::vector<char>({'C'}));
    }
}

int main() {
    test_exception_cleanup();
    JNINativeInterface_ methods{};
    methods.ExceptionCheck = exception_check;
    methods.NewByteArray = new_byte_array;
    methods.SetByteArrayRegion = set_byte_array_region;
    methods.NewObjectV = new_object;
    methods.NewStringUTF = new_string_utf;
    methods.DeleteLocalRef = delete_local;
    JNIEnv env{&methods};
    c_string = reinterpret_cast<jclass>(3);
    m_new_string = reinterpret_cast<jmethodID>(4);

    // Max jsize is representable and must reach JNI unchanged. Force the
    // allocation to fail before any synthetic-length byte read can occur.
    reset_state();
    override_length = true;
    synthetic_length = static_cast<size_t>(std::numeric_limits<jsize>::max());
    fail_new_byte_array = true;
    assert(jni_new_string(&env, "payload") == nullptr);
    assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 0);
    assert(new_object_calls == 0 && delete_local_calls == 0 && pending_exception);

    for (const size_t length : {
             static_cast<size_t>(std::numeric_limits<jsize>::max()) + 1,
             std::numeric_limits<size_t>::max()}) {
        reset_state();
        override_length = true;
        synthetic_length = length;
        assert(jni_new_string(&env, "payload") == nullptr);
        assert(new_byte_array_calls == 0 && set_byte_array_region_calls == 0);
        assert(new_object_calls == 0 && new_string_utf_calls == 0);
        assert(delete_local_calls == 0 && !pending_exception);
    }

    reset_state();
    fail_new_byte_array = true;
    assert(jni_new_string(&env, "payload") == nullptr);
    assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 0);
    assert(new_string_utf_calls == 0 && delete_local_calls == 0);
    assert(pending_exception);

    reset_state();
    fail_set_byte_array_region = true;
    assert(jni_new_string(&env, "payload") == nullptr);
    assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 1);
    assert(new_object_calls == 0 && new_string_utf_calls == 0);
    assert(delete_local_calls == 1 && pending_exception);

    reset_state();
    fail_new_object = true;
    assert(jni_new_string(&env, "payload") == nullptr);
    assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 1);
    assert(new_object_calls == 1 && new_string_utf_calls == 0);
    assert(delete_local_calls == 1 && pending_exception);

    // JNI failure guards must handle null without a pending exception and
    // non-null references with a pending exception independently. In the
    // latter case every returned local reference must still be released.
    for (bool fail_at_allocation : {true, false}) {
        for (bool nonnull_with_exception : {false, true}) {
            reset_state();
            fail_new_byte_array = fail_at_allocation;
            fail_new_object = !fail_at_allocation;
            raise_failure_exception = nonnull_with_exception;
            return_reference_on_failure = nonnull_with_exception;
            assert(jni_new_string(&env, "payload") == nullptr);
            assert(new_byte_array_calls == 1);
            assert(set_byte_array_region_calls == (fail_at_allocation ? 0 : 1));
            assert(new_object_calls == (fail_at_allocation ? 0 : 1));
            assert(new_string_utf_calls == 0);
            assert(pending_exception == nonnull_with_exception);
            assert(deleted_arrays == ((!fail_at_allocation || nonnull_with_exception) ? 1 : 0));
            assert(deleted_strings == ((!fail_at_allocation && nonnull_with_exception) ? 1 : 0));
            assert(delete_local_calls == deleted_arrays + deleted_strings);
        }
    }

    reset_state();
    assert(jni_new_string(&env, "payload") == result_string);
    assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 1);
    assert(new_object_calls == 1 && new_string_utf_calls == 0);
    assert(delete_local_calls == 1 && !pending_exception);
    assert(std::memcmp(copied.data(), "payload", 7) == 0);

    // The helper uses strlen/NewByteArray, not Modified UTF-8 NewStringUTF.
    // Pin null normalization, zero-length construction, UTF-8 byte length,
    // and the C-string boundary without claiming Android charset behavior.
    const char utf8[] = "\xe4\xb8\xad\xf0\x9f\x98\x80";
    const char embedded_nul[] = {'a', '\0', 'b', '\0'};
    for (const char *input : {static_cast<const char *>(nullptr), "", utf8, embedded_nul}) {
        reset_state();
        expected_payload = input == nullptr ? "" : input;
        assert(jni_new_string(&env, input) == result_string);
        assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 1);
        assert(new_object_calls == 1 && new_string_utf_calls == 0);
        assert(deleted_arrays == 1 && deleted_strings == 0);
        assert(delete_local_calls == 1 && !pending_exception);
        const auto length = std::strlen(expected_payload);
        assert(std::memcmp(copied.data(), expected_payload, length) == 0);
        assert(copied[length] == '\0');
    }

    for (const char *input : {static_cast<const char *>(nullptr), "", utf8, embedded_nul}) {
        for (int failure_stage = 0; failure_stage < 3; ++failure_stage) {
            reset_state();
            expected_payload = input == nullptr ? "" : input;
            fail_new_byte_array = failure_stage == 0;
            fail_set_byte_array_region = failure_stage == 1;
            fail_new_object = failure_stage == 2;
            assert(jni_new_string(&env, input) == nullptr);
            assert(pending_exception);
            assert(new_byte_array_calls == 1);
            assert(set_byte_array_region_calls == (failure_stage > 0 ? 1 : 0));
            assert(new_object_calls == (failure_stage == 2 ? 1 : 0));
            assert(new_string_utf_calls == 0);
            assert(deleted_arrays == (failure_stage > 0 ? 1 : 0));
            assert(deleted_strings == 0);
            assert(!array_ref_live && !string_ref_live);
        }
    }

    // Nonzero high-bit bytes must survive the C-string -> JNI byte-array
    // boundary unchanged. Do not infer the String constructor's charset.
    std::string nonzero_bytes;
    for (unsigned int value = 1; value <= 255; ++value) {
        nonzero_bytes.push_back(static_cast<char>(value));
    }
    std::string long_payload(65537, 'x');
    for (size_t index = 0; index < long_payload.size(); ++index) {
        long_payload[index] = static_cast<char>(1 + index % 255);
    }
    for (const auto *payload : {&nonzero_bytes, &long_payload}) {
        reset_state();
        expected_payload = payload->c_str();
        assert(jni_new_string(&env, expected_payload) == result_string);
        assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 1);
        assert(new_object_calls == 1 && new_string_utf_calls == 0);
        assert(deleted_arrays == 1 && deleted_strings == 0);
        assert(delete_local_calls == 1 && !pending_exception);
        assert(copied.size() == payload->size() + 1);
        assert(std::memcmp(copied.data(), payload->data(), payload->size()) == 0);
        assert(copied.back() == '\0');
    }
    assert(!array_ref_live && string_ref_live);
}
