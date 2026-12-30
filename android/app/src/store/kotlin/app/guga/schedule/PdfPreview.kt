package app.guga.schedule

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger

// 商店版不包含 PDF 渲染器，也不注册预览通道。
@Suppress("UNUSED_PARAMETER")
internal fun registerPdfPreview(context: Context, messenger: BinaryMessenger) = Unit
