#include "jni_helper.h"

#include <cstdlib>
#include <cstring>
#include <limits>
#include <pthread.h>

static JavaVM *global_vm;

static jclass c_string;
static jmethodID m_new_string;
static jmethodID m_get_bytes;

static pthread_key_t detach_key;
static bool detach_key_ready;

static void detach_current_thread(void *) {
    global_vm->DetachCurrentThread();
}

void initialize_jni(JavaVM *vm, JNIEnv *env) {
    if (vm == nullptr || env == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        return;
    }
    const auto local_string = find_class("java/lang/String");
    if (local_string == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        if (local_string != nullptr) {
            env->DeleteLocalRef(local_string);
        }
        return;
    }
    const auto string_class = reinterpret_cast<jclass>(new_global(local_string));
    env->DeleteLocalRef(local_string);
    if (string_class == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        if (string_class != nullptr) {
            del_global(string_class);
        }
        return;
    }
    const auto new_string_method = find_method(string_class, "<init>", "([B)V");
    if (new_string_method == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        del_global(string_class);
        return;
    }
    const auto get_bytes_method = find_method(string_class, "getBytes", "()[B");
    if (get_bytes_method == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        del_global(string_class);
        return;
    }

    global_vm = vm;
    c_string = string_class;
    m_new_string = new_string_method;
    m_get_bytes = get_bytes_method;
    detach_key_ready = pthread_key_create(&detach_key, detach_current_thread) == 0;
}

bool jni_initialized() {
    return global_vm != nullptr;
}

bool jni_clear_exception(JNIEnv *env) {
    if (env->ExceptionCheck() == JNI_FALSE) {
        return false;
    }
    env->ExceptionDescribe();
    env->ExceptionClear();
    return true;
}

static char *empty_string() {
    return static_cast<char *>(calloc(1, 1));
}

char *jni_get_string(JNIEnv *env, jstring str) {
    if (str == nullptr) {
        return empty_string();
    }
    const auto array = reinterpret_cast<jbyteArray>(env->CallObjectMethod(str, m_get_bytes));
    if (jni_clear_exception(env) || array == nullptr) {
        if (array != nullptr) {
            env->DeleteLocalRef(array);
        }
        return empty_string();
    }
    const int length = env->GetArrayLength(array);
    if (jni_clear_exception(env)) {
        env->DeleteLocalRef(array);
        return empty_string();
    }
    const auto content = static_cast<char *>(malloc(static_cast<size_t>(length) + 1));
    if (content == nullptr) {
        env->DeleteLocalRef(array);
        return empty_string();
    }
    env->GetByteArrayRegion(array, 0, length, reinterpret_cast<jbyte *>(content));
    if (jni_clear_exception(env)) {
        free(content);
        env->DeleteLocalRef(array);
        return empty_string();
    }
    env->DeleteLocalRef(array);
    content[length] = 0;
    return content;
}

jstring jni_new_string(JNIEnv *env, const char *str) {
    if (str == nullptr) {
        str = "";
    }
    const auto byte_length = strlen(str);
    // JNI array lengths are signed jsize values; never narrow a larger
    // C-string length into a negative or truncated allocation/copy length.
    if (byte_length > static_cast<size_t>(std::numeric_limits<jsize>::max())) {
        return nullptr;
    }
    const auto length = static_cast<jsize>(byte_length);
    const auto array = env->NewByteArray(length);
    if (array == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        if (array != nullptr) {
            env->DeleteLocalRef(array);
        }
        return nullptr;
    }
    env->SetByteArrayRegion(array, 0, length, reinterpret_cast<const jbyte *>(str));
    if (env->ExceptionCheck() == JNI_TRUE) {
        env->DeleteLocalRef(array);
        return nullptr;
    }
    const auto result = reinterpret_cast<jstring>(env->NewObject(c_string, m_new_string, array));
    env->DeleteLocalRef(array);
    if (result == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        if (result != nullptr) {
            env->DeleteLocalRef(result);
        }
        return nullptr;
    }
    return result;
}

void jni_attach_thread(scoped_jni *jni) {
    if (global_vm->GetEnv(reinterpret_cast<void **>(&jni->env), JNI_VERSION_1_6) == JNI_OK) {
        jni->require_release = 0;
        return;
    }
#if defined(__ANDROID__)
    if (global_vm->AttachCurrentThreadAsDaemon(&jni->env, nullptr) != JNI_OK) {
#else
    if (global_vm->AttachCurrentThreadAsDaemon(reinterpret_cast<void **>(&jni->env), nullptr) != JNI_OK) {
#endif
        abort();
    }
    if (detach_key_ready && pthread_setspecific(detach_key, jni->env) == 0) {
        jni->require_release = 0;
        return;
    }
    jni->require_release = 1;
}

void jni_detach_thread(const scoped_jni *env) {
    if (env->require_release) {
        global_vm->DetachCurrentThread();
    }
}

void release_string(char **value) {
    free(*value);
}
