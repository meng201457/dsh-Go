package io.github.ccch1mneyyy.dsh_app.companion

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 伙伴记忆的向量检索。瘦身包不带本地语音/本机推理，编码器（ONNX Runtime）随之删除：
 * 这里不再产生任何向量。
 *
 * 类与通道 `dsh/companion_embeddings` 保留：整文件删掉会让 Dart 端收到
 * MissingPluginException。答复固定为：`load`/`directory`/`unload` 回 null（没有模型），
 * `embed`/`validate` 回 `embedding_unavailable`。调用方据此把记忆检索当作不可用，
 * 按不带向量的路径继续（rank 返回 null），不会假称检索过。
 */
class CompanionEmbeddingPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "directory", "load", "unload" -> result.success(null)
            "embed", "validate" -> result.error(UNAVAILABLE, "This build has no local encoder", null)
            else -> result.notImplemented()
        }
    }

    companion object {
        private const val CHANNEL = "dsh/companion_embeddings"
        private const val UNAVAILABLE = "embedding_unavailable"
    }
}
