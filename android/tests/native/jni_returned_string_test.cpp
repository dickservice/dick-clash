#include "returned_string_jni_fixture.h"
#include <limits>

using namespace returned_string_fixture;

static bool scoped_string_early_return(MockJni &jni) {
    scoped_string value = jni_get_string(&jni.env, make_string("scoped"));
    assert(value != nullptr && std::strcmp(value, "scoped") == 0);
    return true;
}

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

    auto payload = name == "embedded-nul" ? std::string("a\0b", 3) :
                   name == "empty-string" ? std::string() : std::string("payload");
    // getBytes() has already chosen the Java charset. The native helper must
    // copy its byte array by length, not reinterpret UTF-8 or stop at NUL.
    if (name == "utf8-bytes") payload = "\xe4\xb8\xad\xf0\x9f\x98\x80";
    if (name == "all-byte-values") {
        payload.clear();
        for (unsigned int byte = 0; byte < 256; ++byte) {
            payload.push_back(static_cast<char>(byte));
        }
    }
    if (name == "large-binary-array") {
        payload.clear();
        for (unsigned int byte = 0; byte < 65537; ++byte) {
            payload.push_back(static_cast<char>(byte % 256));
        }
    }
    const auto input = make_string(payload);
    if (name == "null-array" || name == "null-array-fallback-failure") {
        state.bytes_result = BytesResult::null_array;
    }
    if (name == "exception-null-array" || name == "exception-null-array-fallback-failure") {
        state.bytes_result = BytesResult::throw_null;
    }
    if (name == "exception-nonnull-array" || name == "exception-array-fallback-failure") {
        state.bytes_result = BytesResult::throw_array;
    }
    state.fail_length = name == "array-length-exception" ||
                        name == "length-exception-fallback-failure";
    state.fail_malloc = name == "malloc-failure" || name == "both-allocations-fail" ||
                        name == "max-jsize-allocation-failure";
    if (name == "max-jsize-allocation-failure") {
        state.reported_length = std::numeric_limits<jsize>::max();
    }
    state.fail_calloc = name == "both-allocations-fail" ||
                        name == "region-exception-fallback-failure" ||
                        name == "null-array-fallback-failure" ||
                        name == "exception-null-array-fallback-failure" ||
                        name == "exception-array-fallback-failure" ||
                        name == "length-exception-fallback-failure";
    state.fail_region = name == "region-exception" || name == "partial-region-exception" ||
                        name == "region-exception-fallback-failure";
    state.partial_region = name == "partial-region-exception";

    auto result = jni_get_string(&jni.env, input);
    const bool success = name == "success" || name == "empty-string" || name == "embedded-nul" ||
                         name == "utf8-bytes" || name == "all-byte-values" ||
                         name == "large-binary-array";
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
    const bool no_array = state.bytes_result == BytesResult::null_array ||
                          state.bytes_result == BytesResult::throw_null;
    assert(state.deleted.size() == (no_array ? 0 : 1));
    if (state.bytes_result != BytesResult::success) {
        assert(state.length_calls == 0 && state.region_calls == 0 && state.malloc_calls == 0);
    }
    if (state.fail_length) {
        assert(state.length_calls == 1 && state.region_calls == 0 && state.malloc_calls == 0);
    }
    if (state.fail_malloc) {
        assert(state.malloc_calls == 1 && state.region_calls == 0);
        const auto expected_length = state.reported_length >= 0 ?
            static_cast<size_t>(state.reported_length) : payload.size();
        assert(state.requested_malloc_length == expected_length + 1);
    }
    if (state.fail_region) {
        assert(state.region_calls == 1 && state.free_calls == (state.fail_calloc ? 1 : 2));
    }
    const bool exception = state.bytes_result == BytesResult::throw_null ||
                           state.bytes_result == BytesResult::throw_array ||
                           state.fail_length || state.fail_region;
    assert(state.clear_calls == (exception ? 1 : 0));
    assert(state.describe_calls == state.clear_calls);
    expect_input_retained(input);
}

int main(int argc, char **argv) {
    MockJni jni;
    reset();
    assert(scoped_string_early_return(jni));
    assert(state.malloc_calls == 1 && state.free_calls == 1 && state.heap.empty());
    assert(state.arrays.empty() && state.deleted.size() == 1);

    reset();
    {
        scoped_string value = jni_get_string(&jni.env, nullptr);
        assert(value != nullptr && value[0] == '\0');
        assert(state.calloc_calls == 1 && state.free_calls == 0 && state.heap.size() == 1);
    }
    assert(state.free_calls == 1 && state.heap.empty());

    reset();
    state.fail_calloc = true;
    {
        scoped_string value = jni_get_string(&jni.env, nullptr);
        assert(value == nullptr);
    }
    assert(state.free_calls == 0 && state.heap.empty());

    reset();
    {
        scoped_string outer = jni_get_string(&jni.env, make_string("outer"));
        assert(outer != nullptr && state.heap.count(outer) == 1);
        {
            scoped_string inner = jni_get_string(&jni.env, make_string("inner"));
            assert(inner != nullptr && inner != outer && state.heap.size() == 2);
            assert(std::strcmp(outer, "outer") == 0);
            assert(std::strcmp(inner, "inner") == 0);
        }
        assert(state.free_calls == 1 && state.heap.size() == 1);
        assert(state.heap.count(outer) == 1 && std::strcmp(outer, "outer") == 0);
        {
            state.bytes_result = BytesResult::throw_array;
            scoped_string fallback = jni_get_string(&jni.env, make_string("failure"));
            assert(fallback != nullptr && fallback != outer && fallback[0] == '\0');
            assert(!state.pending && state.clear_calls == 1 && state.heap.size() == 2);
        }
        assert(state.free_calls == 2 && state.heap.size() == 1);
        assert(state.heap.count(outer) == 1 && std::strcmp(outer, "outer") == 0);
        assert(state.arrays.empty() && state.deleted.size() == 3);
    }
    assert(state.free_calls == 3 && state.heap.empty());

    reset();
    bool caught = false;
    {
        scoped_string outer = jni_get_string(&jni.env, make_string("survivor"));
        try {
            scoped_string inner = jni_get_string(&jni.env, make_string("unwind"));
            assert(inner != nullptr && inner != outer && state.heap.size() == 2);
            throw 73;
        } catch (int value) {
            caught = value == 73;
            assert(state.free_calls == 1 && state.heap.size() == 1);
            assert(state.heap.count(outer) == 1 && std::strcmp(outer, "survivor") == 0);
            assert(state.arrays.empty() && state.deleted.size() == 2);
        }
        assert(caught);
    }
    assert(state.free_calls == 2 && state.heap.empty());

    const char *cases[] = {
        "null-input", "null-input-allocation-failure", "null-array", "exception-null-array",
        "exception-nonnull-array", "array-length-exception", "malloc-failure",
        "both-allocations-fail", "region-exception", "partial-region-exception",
        "region-exception-fallback-failure", "success", "empty-string", "embedded-nul",
        "utf8-bytes", "all-byte-values", "large-binary-array",
        "max-jsize-allocation-failure",
        // Every early fallback must tolerate its own allocation failing while
        // still clearing JNI exceptions and releasing any returned array ref.
        "null-array-fallback-failure", "exception-null-array-fallback-failure",
        "exception-array-fallback-failure", "length-exception-fallback-failure",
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
