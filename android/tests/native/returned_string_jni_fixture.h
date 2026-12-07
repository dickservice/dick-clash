#pragma once

#include <cassert>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#include <jni.h>
#include <pthread.h>
#include <stdlib.h>

namespace returned_string_fixture {

enum class BytesResult { success, null_array, throw_null, throw_array };

struct State {
    bool pending = false;
    bool fail_length = false;
    bool fail_region = false;
    bool partial_region = false;
    bool fail_malloc = false;
    bool fail_calloc = false;
    bool resolver_null = false;
    bool resolver_exception = false;
    BytesResult bytes_result = BytesResult::success;
    int bytes_calls = 0;
    int length_calls = 0;
    int region_calls = 0;
    int malloc_calls = 0;
    size_t requested_malloc_length = 0;
    jsize reported_length = -1;
    int calloc_calls = 0;
    int free_calls = 0;
    int describe_calls = 0;
    int clear_calls = 0;
    int resolver_calls = 0;
    int get_env_calls = 0;
    int new_array_calls = 0;
    int new_object_calls = 0;
    int global_refs = 0;
    uintptr_t next_ref = 32;
    int protocol = 6;
    int uid = 42;
    std::string source = "source";
    std::string target = "target";
    std::string package = "com.example.owner";
    std::map<jobject, std::string> strings;
    std::map<jobject, std::string> arrays;
    std::map<void *, size_t> heap;
    std::vector<jobject> deleted;
};

static State state;
static JNIEnv *active_env;
static const auto callback = reinterpret_cast<jobject>(1);
static const auto string_class = reinterpret_cast<jclass>(2);
static const auto constructor_method = reinterpret_cast<jmethodID>(3);
static const auto bytes_method = reinterpret_cast<jmethodID>(4);
static const auto resolver_method = reinterpret_cast<jmethodID>(5);

static void *allocate(size_t length) {
    ++state.malloc_calls;
    state.requested_malloc_length = length;
    if (state.fail_malloc) {
        return nullptr;
    }
    auto value = std::malloc(length);
    assert(value != nullptr);
    std::memset(value, 0xa5, length);
    state.heap.emplace(value, length);
    return value;
}

static void *allocate_zeroed(size_t count, size_t length) {
    ++state.calloc_calls;
    if (state.fail_calloc) {
        return nullptr;
    }
    auto value = std::calloc(count, length);
    assert(value != nullptr);
    state.heap.emplace(value, count * length);
    return value;
}

static void release(void *value) {
    if (value != nullptr) {
        ++state.free_calls;
        state.heap.erase(value);
    }
    std::free(value);
}

}

#define malloc returned_string_fixture::allocate
#define calloc returned_string_fixture::allocate_zeroed
#define free returned_string_fixture::release
#include "../../core/src/main/cpp/jni_helper.cpp"
#undef free
#undef calloc
#undef malloc

namespace returned_string_fixture {

static jstring make_string(const std::string &value) {
    const auto ref = reinterpret_cast<jstring>(state.next_ref++);
    state.strings.emplace(ref, value);
    return ref;
}

static jbyteArray make_array(const std::string &value) {
    const auto ref = reinterpret_cast<jbyteArray>(state.next_ref++);
    state.arrays.emplace(ref, value);
    return ref;
}

static jboolean JNICALL exception_check(JNIEnv *) {
    return state.pending ? JNI_TRUE : JNI_FALSE;
}

static void JNICALL exception_describe(JNIEnv *) {
    assert(state.pending);
    ++state.describe_calls;
}

static void JNICALL exception_clear(JNIEnv *) {
    assert(state.pending);
    ++state.clear_calls;
    state.pending = false;
}

static void JNICALL delete_local(JNIEnv *, jobject value) {
    assert(value != nullptr);
    const auto erased = state.strings.erase(value) + state.arrays.erase(value);
    assert(erased == 1);
    state.deleted.push_back(value);
}

static jobject JNICALL call_object(JNIEnv *, jobject value, jmethodID method, va_list args) {
    assert(!state.pending);
    if (method == bytes_method) {
        assert(state.strings.count(value) == 1);
        ++state.bytes_calls;
        if (state.bytes_result == BytesResult::null_array ||
            state.bytes_result == BytesResult::throw_null) {
            state.pending = state.bytes_result == BytesResult::throw_null;
            return nullptr;
        }
        const auto array = make_array(state.strings.at(value));
        state.pending = state.bytes_result == BytesResult::throw_array;
        return array;
    }
    assert(method == resolver_method && value == callback);
    assert(va_arg(args, jint) == state.protocol);
    const auto source = va_arg(args, jstring);
    const auto target = va_arg(args, jstring);
    assert(state.strings.at(source) == state.source);
    assert(state.strings.at(target) == state.target);
    assert(va_arg(args, jint) == state.uid);
    ++state.resolver_calls;
    const auto result = state.resolver_null ? nullptr : make_string(state.package);
    state.pending = state.resolver_exception;
    return result;
}

static jsize JNICALL array_length(JNIEnv *, jarray value) {
    assert(!state.pending && state.arrays.count(value) == 1);
    ++state.length_calls;
    if (state.fail_length) {
        state.pending = true;
        return 0;
    }
    return state.reported_length >= 0 ? state.reported_length :
           static_cast<jsize>(state.arrays.at(value).size());
}

static void JNICALL get_region(JNIEnv *, jbyteArray value, jsize start, jsize length,
                                jbyte *destination) {
    assert(!state.pending && state.arrays.count(value) == 1);
    assert(start == 0 && length >= 0 &&
           static_cast<size_t>(length) == state.arrays.at(value).size());
    // The JNI copy must target the live allocation, not an interior pointer,
    // stale buffer, or an undersized allocation lacking space for the NUL.
    assert(state.heap.count(destination) == 1);
    assert(state.heap.at(destination) == static_cast<size_t>(length) + 1);
    assert(static_cast<unsigned char>(destination[length]) == 0xa5);
    ++state.region_calls;
    if (state.fail_region) {
        if (state.partial_region && length > 0) {
            destination[0] = state.arrays.at(value)[0];
        }
        state.pending = true;
        return;
    }
    std::memcpy(destination, state.arrays.at(value).data(), static_cast<size_t>(length));
}

static jbyteArray JNICALL new_array(JNIEnv *, jsize length) {
    assert(!state.pending && length >= 0);
    ++state.new_array_calls;
    return make_array(std::string(static_cast<size_t>(length), '\0'));
}

static void JNICALL set_region(JNIEnv *, jbyteArray value, jsize start, jsize length,
                                const jbyte *source) {
    assert(!state.pending && state.arrays.count(value) == 1);
    assert(start == 0 && static_cast<size_t>(length) == state.arrays.at(value).size());
    state.arrays.at(value).assign(reinterpret_cast<const char *>(source), length);
}

static jobject JNICALL new_object(JNIEnv *, jclass clazz, jmethodID method, va_list args) {
    assert(!state.pending && clazz == string_class && method == constructor_method);
    const auto array = va_arg(args, jbyteArray);
    assert(state.arrays.count(array) == 1);
    ++state.new_object_calls;
    return make_string(state.arrays.at(array));
}

static jobject JNICALL new_global_ref(JNIEnv *, jobject value) {
    assert(!state.pending && value == callback);
    ++state.global_refs;
    return value;
}

static void JNICALL delete_global_ref(JNIEnv *, jobject value) {
    assert(value == callback && state.global_refs > 0);
    --state.global_refs;
}

static jint JNICALL get_env(JavaVM *, void **env, jint version) {
    assert(version == JNI_VERSION_1_6);
    ++state.get_env_calls;
    *env = active_env;
    return JNI_OK;
}

struct MockJni {
    JNINativeInterface_ methods{};
    JNIEnv env{&methods};
    JNIInvokeInterface_ vm_methods{};
    JavaVM vm{&vm_methods};

    MockJni() {
        methods.ExceptionCheck = exception_check;
        methods.ExceptionDescribe = exception_describe;
        methods.ExceptionClear = exception_clear;
        methods.CallObjectMethodV = call_object;
        methods.GetArrayLength = array_length;
        methods.GetByteArrayRegion = get_region;
        methods.DeleteLocalRef = delete_local;
        methods.NewByteArray = new_array;
        methods.SetByteArrayRegion = set_region;
        methods.NewObjectV = new_object;
        methods.NewGlobalRef = new_global_ref;
        methods.DeleteGlobalRef = delete_global_ref;
        vm_methods.GetEnv = get_env;
        active_env = &env;
        global_vm = &vm;
        c_string = string_class;
        m_new_string = constructor_method;
        m_get_bytes = bytes_method;
    }
};

static void reset() {
    assert(state.heap.empty() && state.global_refs == 0);
    state = State{};
}

static void expect_empty_allocation(char *value) {
    assert(value != nullptr && value[0] == '\0');
    assert(state.heap.count(value) == 1 && state.heap.at(value) == 1);
    release(value);
}

static void expect_input_retained(jstring input) {
    assert(!state.pending && state.arrays.empty());
    assert(state.strings.size() == 1 && state.strings.count(input) == 1);
    assert(state.heap.empty());
}

}
