#include "returned_string_jni_fixture.h"

using namespace returned_string_fixture;

static void run_case(MockJni &jni, const std::string &name) {
    reset();
    if (name == "null-input" || name == "null-input-allocation-failure") {
        state.fail_calloc = name == "null-input-allocation-failure";
        auto result = jni_get_string(&jni.env, nullptr);
        if (state.fail_calloc) {
            assert(result == nullptr);
        } else {
            expect_empty_allocation(result);
        }
        assert(state.bytes_calls == 0 && state.deleted.empty());
        assert(state.calloc_calls == 1 && state.malloc_calls == 0 && state.heap.empty());
        return;
    }

    const auto payload = name == "embedded-nul" ? std::string("a\0b", 3) :
                         name == "empty-string" ? std::string() : std::string("payload");
    const auto input = make_string(payload);
    if (name == "null-array") state.bytes_result = BytesResult::null_array;
    if (name == "exception-null-array") state.bytes_result = BytesResult::throw_null;
    if (name == "exception-nonnull-array") state.bytes_result = BytesResult::throw_array;
    state.fail_length = name == "array-length-exception";
    state.fail_malloc = name == "malloc-failure" || name == "both-allocations-fail";
    state.fail_calloc = name == "both-allocations-fail" ||
                        name == "region-exception-fallback-failure";
    state.fail_region = name == "region-exception" || name == "partial-region-exception" ||
                        name == "region-exception-fallback-failure";
    state.partial_region = name == "partial-region-exception";

    auto result = jni_get_string(&jni.env, input);
    const bool success = name == "success" || name == "empty-string" || name == "embedded-nul";
    if (success) {
        assert(result != nullptr && state.heap.at(result) == payload.size() + 1);
        assert(std::memcmp(result, payload.data(), payload.size()) == 0);
        assert(result[payload.size()] == '\0');
        assert(state.malloc_calls == 1 && state.calloc_calls == 0 && state.region_calls == 1);
        release(result);
    } else if (state.fail_calloc) {
        assert(result == nullptr && state.calloc_calls == 1);
    } else {
        expect_empty_allocation(result);
    }

    assert(state.bytes_calls == 1);
    const bool no_array = name == "null-array" || name == "exception-null-array";
    assert(state.deleted.size() == (no_array ? 0 : 1));
    if (state.bytes_result != BytesResult::success) {
        assert(state.length_calls == 0 && state.region_calls == 0 && state.malloc_calls == 0);
    }
    if (state.fail_length) {
        assert(state.length_calls == 1 && state.region_calls == 0 && state.malloc_calls == 0);
    }
    if (state.fail_malloc) {
        assert(state.malloc_calls == 1 && state.region_calls == 0);
    }
    if (state.fail_region) {
        assert(state.region_calls == 1 && state.free_calls == (state.fail_calloc ? 1 : 2));
    }
    const bool exception = name == "exception-null-array" || name == "exception-nonnull-array" ||
                           state.fail_length || state.fail_region;
    assert(state.clear_calls == (exception ? 1 : 0));
    assert(state.describe_calls == state.clear_calls);
    expect_input_retained(input);
}

int main(int argc, char **argv) {
    MockJni jni;
    const char *cases[] = {
        "null-input", "null-input-allocation-failure", "null-array", "exception-null-array",
        "exception-nonnull-array", "array-length-exception", "malloc-failure",
        "both-allocations-fail", "region-exception", "partial-region-exception",
        "region-exception-fallback-failure", "success", "empty-string", "embedded-nul",
    };
    int passed = 0;
    for (const auto name : cases) {
        if (argc > 1 && std::strcmp(argv[1], name) != 0) continue;
        run_case(jni, name);
        ++passed;
    }
    assert(passed > 0);
    std::printf("JNI returned-string conversion: %d cases passed\n", passed);
}
