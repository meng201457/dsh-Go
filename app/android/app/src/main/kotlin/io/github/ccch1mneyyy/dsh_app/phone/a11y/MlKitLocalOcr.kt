package io.github.ccch1mneyyy.dsh_app.phone.a11y

import android.content.Context
import android.graphics.Bitmap

/**
 * 瘦身包不带本地 OCR：只保留 [LocalOcr] 的接入点，识别一律报告
 * [LocalOcrResult.Reason.NOT_INSTALLED]，调用方的降级路径照旧。
 */
internal class MlKitLocalOcr private constructor(context: Context) : LocalOcr {
    val enabled: Boolean get() = false

    /** Snapshot for the caller's same-observation read/format boundary: never current. */
    internal fun enabledEpoch(): Long? = null

    override val unavailableReason = LocalOcrResult.Reason.NOT_INSTALLED

    /** The settings writer's sink (PhoneControl): nothing to switch on. */
    fun setEnabled(value: Boolean) {}

    override fun recognize(bitmap: Bitmap, deadlineUptimeMs: Long, cancelled: () -> Boolean) =
        LocalOcrResult.Unavailable(unavailableReason)

    companion object {
        internal const val PREFS = "dsh_phone_local_ocr"
        internal const val KEY = "enabled"

        @Volatile private var instance: MlKitLocalOcr? = null

        internal fun get(context: Context): MlKitLocalOcr = instance ?: synchronized(this) {
            instance ?: MlKitLocalOcr(context).also { instance = it }
        }
    }
}
