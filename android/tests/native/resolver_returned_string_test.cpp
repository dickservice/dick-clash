#include "returned_string_jni_fixture.h"
#define free returned_string_fixture::release
#include "core.cpp"
#undef free
#include "../../../core/bride.c"

using namespace returned_string_fixture;

static jobject deferred_callback;
static char *deferred_init;
static char *deferred_setup;

extern "C" void quickSetup(void *value, char *init, char *setup) {
    assert(deferred_callback == nullptr && deferred_init == nullptr && deferred_setup == nullptr);
    deferred_callback = static_cast<jobject>(value);
    deferred_init = init;
    deferred_setup = setup;
}

static void run_case(const std::string &name) {
    reset();
    state.resolver_null = name == "null-result" || name == "callback-exception-null";
    state.resolver_exception = name == "callback-exception-null" ||
                               name == "callback-exception-nonnull";
    state.pending = name == "pending-exception";
    if (name == "get-bytes-null") state.bytes_result = BytesResult::null_array;
    if (name == "get-bytes-exception") state.bytes_result = BytesResult::throw_array;
    state.fail_length = name == "array-length-exception";
    state.fail_region = name == "region-exception";
    state.fail_malloc = name == "malloc-failure";
    if (name == "empty-result") state.package.clear();
    m_tun_interface_resolve_process = resolver_method;
    auto result = resolve_process(
            name == "null-callback" ? nullptr : callback, 6, "source", "target", 42);
    assert(result != nullptr);
    const bool success = name == "returned-string" || name == "empty-result";
    assert(std::strcmp(result, success ? state.package.c_str() : "") == 0);
    if (success) {
        assert(state.heap.at(result) == state.package.size() + 1);
        assert(result[state.package.size()] == '\0');
    }
    free_string(result);
    assert(state.heap.empty() && state.strings.empty() && state.arrays.empty() && !state.pending);
    assert(state.global_refs == 0);
    const bool skipped = name == "null-callback" || name == "pending-exception";
    assert(state.resolver_calls == (skipped ? 0 : 1));
    assert(state.new_array_calls == (skipped ? 0 : 2));
    assert(state.new_object_calls == state.new_array_calls);
    const bool converted = !skipped && !state.resolver_null && !state.resolver_exception;
    assert(state.bytes_calls == (converted ? 1 : 0));
    assert(state.deleted.size() == (skipped ? 0 : state.resolver_null ? 4 :
                                    name == "get-bytes-null" ? 5 :
                                    state.resolver_exception ? 5 : 6));
    const bool exception = state.resolver_exception || name == "pending-exception" ||
                           state.fail_length || state.fail_region || name == "get-bytes-exception";
    assert(state.clear_calls == (exception ? 1 : 0));
    assert(state.describe_calls == state.clear_calls);
}

static void quick_setup_ownership(MockJni &jni) {
    reset();
    const auto init = make_string("init-payload");
    const auto setup = make_string("setup-payload");
    Java_com_follow_clash_core_Core_quickSetup(&jni.env, nullptr, init, setup, callback);
    assert(deferred_callback == callback && state.global_refs == 1);
    assert(state.heap.count(deferred_init) == 1 && state.heap.count(deferred_setup) == 1);
    jni.env.DeleteLocalRef(init);
    jni.env.DeleteLocalRef(setup);
    assert(state.strings.empty() && state.arrays.empty());
    assert(std::strcmp(deferred_init, "init-payload") == 0);
    assert(std::strcmp(deferred_setup, "setup-payload") == 0);
    free_string(deferred_init);
    free_string(deferred_setup);
    release_object(deferred_callback);
    deferred_callback = nullptr;
    deferred_init = deferred_setup = nullptr;
    assert(state.heap.empty() && state.global_refs == 0 && !state.pending);
}

int main(int argc, char **argv) {
    MockJni jni;
    resolve_process_func = call_tun_interface_resolve_process_impl;
    free_string_func = free_string_impl;
    release_object_func = release_jni_object_impl;
    const char *cases[] = {
        "null-callback", "pending-exception", "null-result",
        "callback-exception-null", "callback-exception-nonnull", "returned-string",
        "empty-result", "get-bytes-null", "get-bytes-exception", "array-length-exception",
        "region-exception", "malloc-failure", "quick-setup-ownership",
    };
    int passed = 0;
    for (const auto name : cases) {
        if (argc > 1 && std::strcmp(argv[1], name) != 0) continue;
        if (std::strcmp(name, "quick-setup-ownership") == 0) {
            quick_setup_ownership(jni);
        } else {
            run_case(name);
        }
        ++passed;
    }
    assert(passed > 0);
    std::printf("Resolver returned-string/ownership: %d cases passed\n", passed);
}
