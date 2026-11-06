#include <cassert>
#include <cstdarg>
#include <cstring>

#include "../../core/src/main/cpp/jni_helper.cpp"

static bool pending_exception;
static bool fail_new_byte_array;
static bool fail_set_byte_array_region;
static bool fail_new_object;
static int new_byte_array_calls;
static int set_byte_array_region_calls;
static int new_object_calls;
static int new_string_utf_calls;
static int delete_local_calls;
static char copied[32];

static const auto byte_array = reinterpret_cast<jbyteArray>(1);
static const auto result_string = reinterpret_cast<jstring>(2);

static jboolean JNICALL exception_check(JNIEnv *) {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
}

static jbyteArray JNICALL new_byte_array(JNIEnv *, jsize length) {
    assert(length == 7);
    ++new_byte_array_calls;
    if (fail_new_byte_array) {
        pending_exception = true;
        return nullptr;
    }
    return byte_array;
}

static void JNICALL set_byte_array_region(JNIEnv *, jbyteArray array, jsize start,
                                          jsize length, const jbyte *value) {
    assert(array == byte_array && start == 0 && length == 7);
    ++set_byte_array_region_calls;
    if (fail_set_byte_array_region) {
        pending_exception = true;
        return;
    }
    std::memcpy(copied, value, static_cast<size_t>(length));
}

static jobject JNICALL new_object(JNIEnv *, jclass clazz, jmethodID method, va_list args) {
    assert(clazz == c_string && method == m_new_string);
    assert(va_arg(args, jbyteArray) == byte_array);
    ++new_object_calls;
    if (fail_new_object) {
        pending_exception = true;
        return nullptr;
    }
    return result_string;
}

static jstring JNICALL new_string_utf(JNIEnv *, const char *) {
    ++new_string_utf_calls;
    return nullptr;
}

static void JNICALL delete_local(JNIEnv *, jobject object) {
    assert(object == byte_array || object == result_string);
    ++delete_local_calls;
}

static void reset_state() {
    pending_exception = false;
    fail_new_byte_array = false;
    fail_set_byte_array_region = false;
    fail_new_object = false;
    new_byte_array_calls = 0;
    set_byte_array_region_calls = 0;
    new_object_calls = 0;
    new_string_utf_calls = 0;
    delete_local_calls = 0;
    std::memset(copied, 0, sizeof(copied));
}

int main() {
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

    reset_state();
    assert(jni_new_string(&env, "payload") == result_string);
    assert(new_byte_array_calls == 1 && set_byte_array_region_calls == 1);
    assert(new_object_calls == 1 && new_string_utf_calls == 0);
    assert(delete_local_calls == 1 && !pending_exception);
    assert(std::memcmp(copied, "payload", 7) == 0);
}
