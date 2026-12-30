package app.guga.schedule

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import kotlin.math.roundToInt

private const val EDGE = 1600
private const val MAX_OUTPUT = 4 * 1024 * 1024

// 串行后台队列，一次只分配一页的位图，不持有 Activity 或跨调用的文件句柄。
internal fun registerPdfPreview(context: Context, messenger: BinaryMessenger) {
    val channel = MethodChannel(
        messenger, "guga/pdf_preview", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue(),
    )
    channel.setMethodCallHandler { call, result ->
        if (call.method != "render") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        val images = try {
            renderPages(context, call.arguments as? Map<*, *>)
        } catch (_: Exception) {
            null
        } catch (_: OutOfMemoryError) {
            null
        }
        result.success(images)
    }
}

private fun renderPages(context: Context, args: Map<*, *>?): List<ByteArray>? {
    val bytes = args?.get("bytes") as? ByteArray ?: return null
    val expected = args["pageCount"] as? Int ?: return null
    val pages = args["pages"] as? List<*> ?: return null
    val edge = args["maxEdge"] as? Int ?: return null
    if (bytes.size !in 1..(8 * 1024 * 1024) || expected !in 1..200 ||
        edge !in 1..EDGE || pages.size !in 1..12 || pages.size * edge * edge > EDGE * EDGE
    ) return null
    val numbers = pages.map { it as? Int ?: return null }
    if (numbers.any { it !in 1..expected } || numbers.distinct().size != numbers.size) return null

    // 仅接收 Dart 已对照复制权限校验过的字节。PdfRenderer 需要可定位的文件描述符。
    // 先移除私有空文件的目录项，成功后才写入，关闭句柄即回收，不接收路径或 URI。
    val temp = File.createTempFile("pdf-page-", ".tmp", context.cacheDir)
    try {
        RandomAccessFile(temp, "rw").use { source ->
            if (!temp.delete()) return null
            source.write(bytes)
            source.seek(0)
            ParcelFileDescriptor.dup(source.fd).use { descriptor ->
                PdfRenderer(descriptor).use { pdf ->
                    if (pdf.pageCount != expected) return null
                    var total = 0
                    return numbers.map { number ->
                        val jpeg = pdf.openPage(number - 1).use { it.jpeg(edge) }
                        total += jpeg.size
                        if (total > MAX_OUTPUT) return null
                        jpeg
                    }
                }
            }
        }
    } finally {
        if (temp.exists()) temp.delete()
    }
}

private fun PdfRenderer.Page.jpeg(edge: Int): ByteArray {
    require(width > 0 && height > 0)
    val scale = edge.toDouble() / maxOf(width, height)
    val bitmap = Bitmap.createBitmap(
        (width * scale).roundToInt().coerceAtLeast(1),
        (height * scale).roundToInt().coerceAtLeast(1),
        Bitmap.Config.ARGB_8888,
    )
    try {
        bitmap.eraseColor(Color.WHITE)
        render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
        val output = ByteArrayOutputStream()
        check(bitmap.compress(Bitmap.CompressFormat.JPEG, 88, output))
        return output.toByteArray()
    } finally {
        bitmap.recycle()
    }
}
