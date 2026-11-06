#include <jni.h>

#include <cstring>

#include "jni_helper.h"
#include "libclash.h"
#include "bride.h"

static jobject retain_global_or_throw(JNIEnv *env, jobject object, const char *message) {
    const auto retained = env->NewGlobalRef(object);
    if (retained != nullptr) {
        if (env->ExceptionCheck() == JNI_TRUE) {
            env->DeleteGlobalRef(retained);
            return nullptr;
        }
        return retained;
    }
    if (env->ExceptionCheck() == JNI_FALSE) {
        const auto error = env->FindClass("java/lang/IllegalStateException");
        if (error != nullptr) {
            env->ThrowNew(error, message);
            env->DeleteLocalRef(error);
        }
    }
    return nullptr;
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_startTun(JNIEnv *env, jobject thiz, jint fd, jobject cb,
                                         jstring stack, jstring address, jstring dns) {
    auto interface = new_global(cb);
    if (jni_clear_exception(env)) {
        if (interface != nullptr) {
            del_global(interface);
        }
        interface = nullptr;
    }
    // Go owns the transferred fd even when retaining the callback failed.
    if (!startTUN(interface, fd, get_string(stack), get_string(address), get_string(dns))) {
        const auto error = env->FindClass("java/lang/IllegalStateException");
        if (error != nullptr) {
            env->ThrowNew(error, "Native TUN startup failed");
            env->DeleteLocalRef(error);
        }
    }
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_stopTun(JNIEnv *env, jobject thiz) {
    stopTun();
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_forceGC(JNIEnv *env, jobject thiz) {
    forceGC();
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_updateDNS(JNIEnv *env, jobject thiz, jstring dns) {
    updateDns(get_string(dns));
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_invokeAction(JNIEnv *env, jobject thiz, jstring data, jobject cb) {
    const auto interface = retain_global_or_throw(env, cb, "Unable to retain action callback");
    if (interface == nullptr) {
        return;
    }
    invokeAction(interface, get_string(data));
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_setEventListener(JNIEnv *env, jobject thiz, jobject cb) {
    if (cb != nullptr) {
        const auto interface = retain_global_or_throw(env, cb, "Unable to retain event listener");
        if (interface == nullptr) {
            return;
        }
        setEventListener(interface);
    } else {
        setEventListener(nullptr);
    }
}

extern "C"
JNIEXPORT jstring JNICALL
Java_com_follow_clash_core_Core_getTraffic(JNIEnv *env, jobject thiz,
                                           const jboolean only_statistics_proxy) {
    scoped_string traffic = getTraffic(only_statistics_proxy);
    return new_string(traffic);
}

extern "C"
JNIEXPORT jstring JNICALL
Java_com_follow_clash_core_Core_getTotalTraffic(JNIEnv *env, jobject thiz,
                                                const jboolean only_statistics_proxy) {
    scoped_string traffic = getTotalTraffic(only_statistics_proxy);
    return new_string(traffic);
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_suspended(JNIEnv *env, jobject thiz, jboolean suspended) {
    suspend(suspended);
}

extern "C"
JNIEXPORT void JNICALL
Java_com_follow_clash_core_Core_quickSetup(JNIEnv *env, jobject thiz, jstring init_params_string,
                                           jstring setup_params_string, jobject cb) {
    const auto interface = retain_global_or_throw(env, cb, "Unable to retain setup callback");
    if (interface == nullptr) {
        return;
    }
    quickSetup(interface, get_string(init_params_string), get_string(setup_params_string));
}


static jmethodID m_tun_interface_protect;
static jmethodID m_tun_interface_resolve_process;
static jmethodID m_invoke_interface_result;


static void release_jni_object_impl(void *obj) {
    ATTACH_JNI();
    del_global(static_cast<jobject>(obj));
}

static void free_string_impl(char *str) {
    free(str);
}

static int call_tun_interface_protect_impl(void *tun_interface, const int fd) {
    // ART aborts the process on a call through a null object, so a callback
    // that was already released has to stop here rather than at the JNI call.
    if (tun_interface == nullptr || m_tun_interface_protect == nullptr) {
        return 0;
    }
    ATTACH_JNI();
    if (env == nullptr || jni_clear_exception(env)) {
        return 0;
    }
    const auto protected_socket = env->CallBooleanMethod(
            static_cast<jobject>(tun_interface), m_tun_interface_protect, fd);
    if (jni_clear_exception(env)) {
        return 0;
    }
    return protected_socket == JNI_TRUE ? 1 : 0;
}

static char *call_tun_interface_resolve_process_impl(void *tun_interface, const int protocol,
                                                     const char *source,
                                                     const char *target,
                                                     const int uid) {
    if (tun_interface == nullptr || m_tun_interface_resolve_process == nullptr) {
        return strdup("");
    }
    ATTACH_JNI();
    if (env == nullptr || jni_clear_exception(env)) {
        return strdup("");
    }
    const auto source_string = new_string(source);
    const auto source_error = jni_clear_exception(env);
    if (source_string == nullptr || source_error) {
        if (source_string != nullptr) {
            env->DeleteLocalRef(source_string);
        }
        return strdup("");
    }
    const auto target_string = new_string(target);
    const auto target_error = jni_clear_exception(env);
    if (target_string == nullptr || target_error) {
        env->DeleteLocalRef(source_string);
        if (target_string != nullptr) {
            env->DeleteLocalRef(target_string);
        }
        return strdup("");
    }
    const auto package_name = reinterpret_cast<jstring>(env->CallObjectMethod(
            static_cast<jobject>(tun_interface), m_tun_interface_resolve_process,
            protocol, source_string, target_string, uid));
    const auto package_error = jni_clear_exception(env);
    if (source_string != nullptr) {
        env->DeleteLocalRef(source_string);
    }
    if (target_string != nullptr) {
        env->DeleteLocalRef(target_string);
    }
    const auto result = package_error ? strdup("") : get_string(package_name);
    if (package_name != nullptr) {
        env->DeleteLocalRef(package_name);
    }
    return result;
}

static void call_invoke_interface_result_impl(void *invoke_interface, const char *data) {
    if (invoke_interface == nullptr || m_invoke_interface_result == nullptr) {
        return;
    }
    ATTACH_JNI();
    if (env == nullptr || jni_clear_exception(env)) {
        return;
    }
    const auto value = new_string(data);
    const auto value_error = jni_clear_exception(env);
    if (value == nullptr || value_error) {
        if (value != nullptr) {
            env->DeleteLocalRef(value);
        }
        return;
    }
    env->CallVoidMethod(static_cast<jobject>(invoke_interface),
                        m_invoke_interface_result,
                        value);
    jni_clear_exception(env);
    if (value != nullptr) {
        env->DeleteLocalRef(value);
    }
}

extern "C"
JNIEXPORT jint JNICALL
JNI_OnLoad(JavaVM *vm, void *) {
    JNIEnv *env = nullptr;
    if (vm == nullptr ||
        vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK ||
        env == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        return JNI_ERR;
    }

    const auto c_tun_interface = find_class("com/follow/clash/core/TunInterface");
    if (c_tun_interface == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        if (c_tun_interface != nullptr) {
            env->DeleteLocalRef(c_tun_interface);
        }
        return JNI_ERR;
    }
    const auto protect_method = find_method(c_tun_interface, "protect", "(I)Z");
    if (protect_method == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        env->DeleteLocalRef(c_tun_interface);
        return JNI_ERR;
    }
    const auto resolve_method = find_method(c_tun_interface, "resolverProcess",
            "(ILjava/lang/String;Ljava/lang/String;I)Ljava/lang/String;");
    env->DeleteLocalRef(c_tun_interface);
    if (resolve_method == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        return JNI_ERR;
    }

    const auto c_invoke_interface = find_class("com/follow/clash/core/InvokeInterface");
    if (c_invoke_interface == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        if (c_invoke_interface != nullptr) {
            env->DeleteLocalRef(c_invoke_interface);
        }
        return JNI_ERR;
    }
    const auto result_method = find_method(c_invoke_interface, "onResult", "(Ljava/lang/String;)V");
    env->DeleteLocalRef(c_invoke_interface);
    if (result_method == nullptr || env->ExceptionCheck() == JNI_TRUE) {
        return JNI_ERR;
    }

    initialize_jni(vm, env);
    if (!jni_initialized()) {
        return JNI_ERR;
    }
    m_tun_interface_protect = protect_method;
    m_tun_interface_resolve_process = resolve_method;
    m_invoke_interface_result = result_method;

    protect_func = &call_tun_interface_protect_impl;
    resolve_process_func = &call_tun_interface_resolve_process_impl;
    result_func = &call_invoke_interface_result_impl;
    release_object_func = &release_jni_object_impl;
    free_string_func = &free_string_impl;

    return JNI_VERSION_1_6;
}
