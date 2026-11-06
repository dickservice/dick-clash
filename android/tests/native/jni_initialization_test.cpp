#include <cassert>
#include <cerrno>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#include <vector>
#include <jni.h>
#include <pthread.h>

static bool fail_key_creation;
static int key_creations;

static int create_test_key(pthread_key_t *key, void (*destructor)(void *)) {
    ++key_creations;
    return fail_key_creation ? EAGAIN : pthread_key_create(key, destructor);
}

#define pthread_key_create create_test_key
#include "jni_helper.cpp"
#undef pthread_key_create
#include "core.cpp"
#include "../../../core/bride.c"

namespace {

enum class Kind { string_class, tun_class, invoke_class, callback, string, bytes };
enum class Fault { none, null_value, null_exception, value_exception };

struct Reference {
    Kind kind;
    bool global;
    std::string bytes;
};

struct State {
    JNIEnv *env = nullptr;
    std::string failure_point;
    Fault fault = Fault::none;
    bool pending = false;
    bool callback_exception = false;
    jint env_status = JNI_OK;
    bool null_env = false;
    int get_env_calls = 0;
    int attach_calls = 0;
    int clear_calls = 0;
    int describe_calls = 0;
    int deleted_locals = 0;
    int deleted_globals = 0;
    int protect_calls = 0;
    int resolver_calls = 0;
    int result_calls = 0;
    int global_creations = 0;
    std::vector<std::string> lookups;
    std::map<jobject, std::unique_ptr<Reference>> refs;
} state;

const auto string_constructor = reinterpret_cast<jmethodID>(1);
const auto string_bytes = reinterpret_cast<jmethodID>(2);
const auto protect_method = reinterpret_cast<jmethodID>(3);
const auto resolver_method = reinterpret_cast<jmethodID>(4);
const auto result_method = reinterpret_cast<jmethodID>(5);

void require(bool value, const char *message) {
    if (!value) {
        std::fprintf(stderr, "JNI initialization assertion: %s\n", message);
        std::abort();
    }
}

void unpublished() {
    require(protect_func == nullptr && resolve_process_func == nullptr &&
            result_func == nullptr && release_object_func == nullptr &&
            free_string_func == nullptr, "callbacks published before initialization completed");
}

void jni_operation() {
    require(!state.pending, "JNI operation continued with a pending exception");
}

Reference &reference(jobject object, Kind kind) {
    const auto found = state.refs.find(object);
    require(found != state.refs.end(), "invalid, null, or previously deleted reference");
    require(found->second->kind == kind, "wrong JNI reference kind");
    return *found->second;
}

jobject make_ref(Kind kind, bool global = false, std::string bytes = {}) {
    auto ref = std::make_unique<Reference>(Reference{kind, global, std::move(bytes)});
    const auto object = reinterpret_cast<jobject>(ref.get());
    require(state.refs.emplace(object, std::move(ref)).second, "duplicate reference");
    return object;
}

bool fault_at(const std::string &point) {
    state.lookups.push_back(point);
    const bool failed = state.failure_point == point;
    if (failed && state.fault != Fault::null_value) state.pending = true;
    return failed && state.fault != Fault::value_exception;
}

jint JNICALL get_env(JavaVM *, void **value, jint version) {
    require(version == JNI_VERSION_1_6, "wrong JNI version request");
    ++state.get_env_calls;
    *value = state.null_env || state.env_status != JNI_OK ? nullptr : state.env;
    return state.env_status;
}

jint JNICALL unexpected_attach(JavaVM *, void **, void *) {
    ++state.attach_calls;
    require(false, "initialization unexpectedly attached a thread");
    return JNI_ERR;
}

jint JNICALL unexpected_detach(JavaVM *) {
    require(false, "initialization or borrowed callback detached a thread");
    return JNI_ERR;
}

jboolean JNICALL exception_check(JNIEnv *) {
    return state.pending ? JNI_TRUE : JNI_FALSE;
}

void JNICALL exception_describe(JNIEnv *) { ++state.describe_calls; }
void JNICALL exception_clear(JNIEnv *) { ++state.clear_calls; state.pending = false; }

jclass JNICALL find_test_class(JNIEnv *, const char *name) {
    jni_operation();
    unpublished();
    Kind kind;
    std::string point;
    if (std::strcmp(name, "java/lang/String") == 0) {
        kind = Kind::string_class;
        point = "string-class";
    } else if (std::strcmp(name, "com/follow/clash/core/TunInterface") == 0) {
        kind = Kind::tun_class;
        point = "tun-class";
    } else {
        require(std::strcmp(name, "com/follow/clash/core/InvokeInterface") == 0,
                "unexpected class lookup");
        kind = Kind::invoke_class;
        point = "invoke-class";
    }
    if (fault_at(point)) return nullptr;
    return reinterpret_cast<jclass>(make_ref(kind));
}

jmethodID JNICALL find_test_method(JNIEnv *, jclass clazz, const char *name,
                                  const char *signature) {
    jni_operation();
    unpublished();
    jmethodID method;
    std::string point;
    const char *expected_signature;
    Kind kind;
    if (std::strcmp(name, "<init>") == 0) {
        point = "string-constructor";
        method = string_constructor;
        kind = Kind::string_class;
        expected_signature = "([B)V";
    } else if (std::strcmp(name, "getBytes") == 0) {
        point = "string-bytes";
        method = string_bytes;
        kind = Kind::string_class;
        expected_signature = "()[B";
    } else if (std::strcmp(name, "protect") == 0) {
        point = "protect-method";
        method = protect_method;
        kind = Kind::tun_class;
        expected_signature = "(I)Z";
    } else if (std::strcmp(name, "resolverProcess") == 0) {
        point = "resolver-method";
        method = resolver_method;
        kind = Kind::tun_class;
        expected_signature = "(ILjava/lang/String;Ljava/lang/String;I)Ljava/lang/String;";
    } else {
        require(std::strcmp(name, "onResult") == 0, "unexpected method lookup");
        point = "result-method";
        method = result_method;
        kind = Kind::invoke_class;
        expected_signature = "(Ljava/lang/String;)V";
    }
    reference(clazz, kind);
    require(std::strcmp(signature, expected_signature) == 0, "wrong method descriptor");
    return fault_at(point) ? nullptr : method;
}

jobject JNICALL new_test_global(JNIEnv *, jobject object) {
    jni_operation();
    unpublished();
    reference(object, Kind::string_class);
    ++state.global_creations;
    if (fault_at("string-global")) return nullptr;
    return make_ref(Kind::string_class, true);
}

void JNICALL delete_test_ref(JNIEnv *, jobject object) {
    const auto found = state.refs.find(object);
    require(found != state.refs.end() && !found->second->global,
            "local reference cleanup used wrong ownership or deleted twice");
    ++state.deleted_locals;
    state.refs.erase(found);
}

void JNICALL delete_test_global(JNIEnv *, jobject object) {
    const auto found = state.refs.find(object);
    require(found != state.refs.end() && found->second->global,
            "global reference cleanup used wrong ownership or deleted twice");
    ++state.deleted_globals;
    state.refs.erase(found);
}

jbyteArray JNICALL new_test_array(JNIEnv *, jsize size) {
    jni_operation();
    require(size >= 0, "negative array length");
    return reinterpret_cast<jbyteArray>(make_ref(Kind::bytes, false, std::string(size, '\0')));
}

void JNICALL set_test_bytes(JNIEnv *, jbyteArray array, jsize start, jsize size,
                            const jbyte *bytes) {
    jni_operation();
    auto &ref = reference(array, Kind::bytes);
    require(start == 0 && static_cast<size_t>(size) == ref.bytes.size(), "wrong string copy");
    ref.bytes.assign(reinterpret_cast<const char *>(bytes), size);
}

jobject JNICALL new_test_string(JNIEnv *, jclass clazz, jmethodID method, va_list args) {
    jni_operation();
    require(reference(clazz, Kind::string_class).global && method == string_constructor,
            "string constructed before helper readiness or with wrong method");
    return make_ref(Kind::string, false, reference(va_arg(args, jbyteArray), Kind::bytes).bytes);
}

jobject JNICALL call_test_object(JNIEnv *, jobject object, jmethodID method, va_list args) {
    jni_operation();
    if (method == string_bytes) {
        return make_ref(Kind::bytes, false, reference(object, Kind::string).bytes);
    }
    require(method == resolver_method, "wrong/null object callback method");
    reference(object, Kind::callback);
    require(va_arg(args, jint) == 6, "wrong resolver protocol");
    const auto source = va_arg(args, jstring);
    const auto target = va_arg(args, jstring);
    require(reference(source, Kind::string).bytes == "source" &&
            reference(target, Kind::string).bytes == "target" && va_arg(args, jint) == 42,
            "wrong resolver arguments");
    ++state.resolver_calls;
    if (state.callback_exception) { state.pending = true; return nullptr; }
    return make_ref(Kind::string, false, "package.example");
}

jboolean JNICALL call_test_boolean(JNIEnv *, jobject object, jmethodID method, va_list args) {
    jni_operation();
    reference(object, Kind::callback);
    require(method == protect_method && va_arg(args, jint) == 27, "wrong Boolean callback");
    ++state.protect_calls;
    if (state.callback_exception) state.pending = true;
    return JNI_TRUE;
}

void JNICALL call_test_void(JNIEnv *, jobject object, jmethodID method, va_list args) {
    jni_operation();
    reference(object, Kind::callback);
    require(method == result_method, "wrong/null void callback method");
    require(reference(va_arg(args, jstring), Kind::string).bytes == "payload",
            "wrong result payload");
    ++state.result_calls;
    if (state.callback_exception) state.pending = true;
}

jsize JNICALL test_length(JNIEnv *, jarray array) {
    jni_operation();
    return static_cast<jsize>(reference(array, Kind::bytes).bytes.size());
}

void JNICALL get_test_bytes(JNIEnv *, jbyteArray array, jsize start, jsize size, jbyte *bytes) {
    jni_operation();
    const auto &ref = reference(array, Kind::bytes);
    require(start == 0 && static_cast<size_t>(size) == ref.bytes.size(), "wrong returned bytes");
    std::memcpy(bytes, ref.bytes.data(), size);
}

void inactive_dispatch() {
    unpublished();
    const auto object = make_ref(Kind::callback, true);
    require(protect(object, 27) == 0, "uninitialized protection was successful");
    require(resolve_process(object, 6, "source", "target", 42) == nullptr,
            "uninitialized resolver was called");
    result(object, "payload");
    release_object(object);
    require(call_tun_interface_protect_impl(object, 27) == 0,
            "unready direct protect callback reached Java");
    auto unresolved = call_tun_interface_resolve_process_impl(object, 6, "source", "target", 42);
    require(unresolved != nullptr && unresolved[0] == '\0', "unready resolver was not empty");
    std::free(unresolved);
    call_invoke_interface_result_impl(object, "payload");
    require(state.refs.count(object) == 1 && state.get_env_calls <= 1 &&
            state.protect_calls == 0 && state.resolver_calls == 0 && state.result_calls == 0,
            "uninitialized dispatch invoked native/Java callbacks");
    delete_test_global(state.env, object);
}

void active_dispatch(bool errors) {
    require(protect_func == call_tun_interface_protect_impl &&
            resolve_process_func == call_tun_interface_resolve_process_impl &&
            result_func == call_invoke_interface_result_impl &&
            release_object_func == release_jni_object_impl && free_string_func == free_string_impl,
            "wrong installed native callback");
    state.callback_exception = errors;
    const auto object = make_ref(Kind::callback, true);
    require(protect(object, 27) == (errors ? 0 : 1), "wrong protect result");
    auto package = resolve_process(object, 6, "source", "target", 42);
    require(package != nullptr && std::strcmp(package, errors ? "" : "package.example") == 0,
            "wrong resolver owned result");
    free_string(package);
    result(object, "payload");
    require(!state.pending && state.protect_calls == 1 && state.resolver_calls == 1 &&
            state.result_calls == 1, "callback exception not retired or callback was duplicated");
    require(state.clear_calls == (errors ? 3 : 0) && state.describe_calls == state.clear_calls,
            "wrong callback exception handling");
    const int env_calls = state.get_env_calls;
    require(protect(nullptr, 27) == 0, "null callback protection was successful");
    auto empty = resolve_process(nullptr, 6, "source", "target", 42);
    require(empty != nullptr && empty[0] == '\0', "null callback resolver was not empty");
    free_string(empty);
    result(nullptr, "payload");
    require(state.get_env_calls == env_calls, "null callbacks attached or reached VM");
    release_object(object);
    require(state.refs.size() == 1 && state.refs.count(c_string) == 1,
            "callback dispatch leaked or released a class/callback incorrectly");
}

void null_env_dispatch() {
    const auto object = make_ref(Kind::callback, true);
    state.null_env = true;
    require(protect(object, 27) == 0, "protect accepted a null callback environment");
    auto empty = resolve_process(object, 6, "source", "target", 42);
    require(empty != nullptr && empty[0] == '\0', "resolver accepted a null callback environment");
    free_string(empty);
    result(object, "payload");
    require(state.protect_calls == 0 && state.resolver_calls == 0 && state.result_calls == 0,
            "null-environment callback reached Java");
    state.null_env = false;
    release_object(object);
    require(state.refs.size() == 1 && state.refs.count(c_string) == 1,
            "null-environment callback leaked references");
}

void pending_dispatch() {
    const auto object = make_ref(Kind::callback, true);
    state.pending = true;
    require(protect(object, 27) == 0 && !state.pending, "protect retained an entry exception");
    state.pending = true;
    auto empty = resolve_process(object, 6, "source", "target", 42);
    require(empty != nullptr && empty[0] == '\0' && !state.pending,
            "resolver retained an entry exception");
    free_string(empty);
    state.pending = true;
    result(object, "payload");
    require(!state.pending && state.protect_calls == 0 && state.resolver_calls == 0 &&
            state.result_calls == 0 && state.clear_calls == 3 && state.describe_calls == 3,
            "callback with pending exception reached Java or did not clear it");
    release_object(object);
    require(state.refs.size() == 1 && state.refs.count(c_string) == 1,
            "pending callback leaked references");
}

}  // namespace

int main(int argc, char **argv) {
    require(argc == 2, "provide one isolated initialization case");
    const std::string name = argv[1];
    JNINativeInterface_ methods{};
    methods.FindClass = find_test_class;
    methods.GetMethodID = find_test_method;
    methods.NewGlobalRef = new_test_global;
    methods.DeleteLocalRef = delete_test_ref;
    methods.DeleteGlobalRef = delete_test_global;
    methods.ExceptionCheck = exception_check;
    methods.ExceptionDescribe = exception_describe;
    methods.ExceptionClear = exception_clear;
    methods.NewByteArray = new_test_array;
    methods.SetByteArrayRegion = set_test_bytes;
    methods.NewObjectV = new_test_string;
    methods.CallObjectMethodV = call_test_object;
    methods.CallBooleanMethodV = call_test_boolean;
    methods.CallVoidMethodV = call_test_void;
    methods.GetArrayLength = test_length;
    methods.GetByteArrayRegion = get_test_bytes;
    JNIEnv env{&methods};
    state.env = &env;
    JNIInvokeInterface_ vm_methods{};
    vm_methods.GetEnv = get_env;
    vm_methods.AttachCurrentThreadAsDaemon = unexpected_attach;
    vm_methods.AttachCurrentThread = unexpected_attach;
    vm_methods.DetachCurrentThread = unexpected_detach;
    JavaVM vm{&vm_methods};

    if (name == "before-load") {
        inactive_dispatch();
        require(state.get_env_calls == 0 && state.refs.empty(), "preload dispatch reached VM");
    } else {
        const bool success = name == "success" || name == "callback-errors" ||
                             name == "callback-pending" || name == "callback-null-env" ||
                             name == "tls-key-failure";
        if (name == "get-env-detached") state.env_status = JNI_EDETACHED;
        else if (name == "get-env-version") state.env_status = JNI_EVERSION;
        else if (name == "get-env-error") state.env_status = JNI_ERR;
        else if (name == "get-env-null") state.null_env = true;
        else if (name == "pending-on-entry") state.pending = true;
        else if (!success && name != "null-vm") {
            const auto separator = name.rfind(':');
            require(separator != std::string::npos, "unknown test case");
            state.failure_point = name.substr(0, separator);
            const auto fault = name.substr(separator + 1);
            if (fault == "null") state.fault = Fault::null_value;
            else if (fault == "throw-null") state.fault = Fault::null_exception;
            else if (fault == "throw-value") state.fault = Fault::value_exception;
            else require(false, "unknown failure injection");
        }
        fail_key_creation = name == "tls-key-failure";
        const auto loaded = JNI_OnLoad(name == "null-vm" ? nullptr : &vm, nullptr);
        if (success) {
            require(loaded == JNI_VERSION_1_6 && !state.pending, "successful initialization rejected");
            require(global_vm == &vm && c_string != nullptr &&
                    m_new_string == string_constructor && m_get_bytes == string_bytes &&
                    m_tun_interface_protect == protect_method &&
                    m_tun_interface_resolve_process == resolver_method &&
                    m_invoke_interface_result == result_method, "partial helper or callback readiness");
            const auto initialization_deleted_locals = state.deleted_locals;
            require(state.lookups.size() == 9 && state.global_creations == 1 &&
                    state.deleted_globals == 0, "wrong lookup/global initialization sequence");
            if (name == "callback-pending") pending_dispatch();
            else if (name == "callback-null-env") null_env_dispatch();
            else active_dispatch(name == "callback-errors");
            require(initialization_deleted_locals == 3, "initialization local refs were not released");
            require(state.refs.size() == 1 && reference(c_string, Kind::string_class).global,
                    "OnLoad leaked a local reference or lost the String global");
            require(key_creations == 1 && detach_key_ready == !fail_key_creation,
                    "wrong initialization TLS state");
            env.DeleteGlobalRef(c_string);
            if (detach_key_ready) require(pthread_key_delete(detach_key) == 0, "test key cleanup failed");
        } else {
            require(loaded == JNI_ERR, "failed initialization reported JNI_VERSION_1_6");
            require(state.refs.empty(), "failed initialization retained owned JNI references");
            require(global_vm == nullptr && c_string == nullptr && m_new_string == nullptr &&
                    m_get_bytes == nullptr && m_tun_interface_protect == nullptr &&
                    m_tun_interface_resolve_process == nullptr && m_invoke_interface_result == nullptr &&
                    !detach_key_ready && key_creations == 0, "failed initialization published partial state");
            require(state.clear_calls == 0 && state.describe_calls == 0,
                    "OnLoad swallowed or described the VM initialization exception");
            const bool expected_pending = name == "pending-on-entry" ||
                                          state.fault == Fault::null_exception ||
                                          state.fault == Fault::value_exception;
            require(state.pending == expected_pending, "initialization exception was not preserved");
            if (!state.failure_point.empty()) {
                require(!state.lookups.empty() && state.lookups.back() == state.failure_point,
                        "initialization continued beyond its failed lookup");
            } else {
                require(state.lookups.empty(), "failed VM environment continued with lookups");
            }
            inactive_dispatch();
        }
    }
    require(state.refs.empty() && state.attach_calls == 0, "fixture reference/attachment leak");
    std::printf("JNI initialization case passed: %s (actual C++ source, mocked VM/JNI)\n", name.c_str());
}
