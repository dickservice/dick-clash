package io.flutter.embedding.engine.plugins

import io.flutter.plugin.common.BinaryMessenger

interface FlutterPlugin {
    class FlutterPluginBinding(val binaryMessenger: BinaryMessenger)

    fun onAttachedToEngine(binding: FlutterPluginBinding)
    fun onDetachedFromEngine(binding: FlutterPluginBinding)
}
