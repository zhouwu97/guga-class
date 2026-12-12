package app.guga.schedule

import android.app.Activity
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/**
 * 完整版的应用内更新：只把缓存目录 updates/ 里的安装包交给系统安装器。
 * 清单里的 provider 与 REQUEST_INSTALL_PACKAGES 只在完整版合并（见 src/full）。
 */
object AppUpdate {
    private const val APK = "application/vnd.android.package-archive"
    private val safeName = Regex("^[A-Za-z0-9._-]+\\.apk$")

    fun folder(context: Context) = File(context.cacheDir, "updates")

    /** 只认 updates/ 下文件名合规的安装包，防止 Dart 侧传来任意路径。 */
    fun resolve(context: Context, path: String): File? {
        val file = File(path).canonicalFile
        val dir = folder(context).canonicalFile
        return if (file.parentFile == dir && safeName.matches(file.name) && file.isFile) file else null
    }

    fun resolveName(context: Context, name: String?): File? =
        if (name != null && safeName.matches(name)) File(folder(context), name).takeIf { it.isFile } else null

    /** 包名、签名一致且版本更高才放行；返回给用户看的原因，通过时返回 null。 */
    fun check(context: Context, apk: File): String? {
        val pm = context.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
        else @Suppress("DEPRECATION") PackageManager.GET_SIGNATURES
        val archive = pm.getPackageArchiveInfo(apk.path, flags) ?: return "安装包已损坏，请重新下载"
        if (archive.packageName != context.packageName) return "安装包不是咕嘎课程表"
        val current = pm.getPackageInfo(context.packageName, flags)
        if (versionCode(archive) <= versionCode(current)) return "安装包不比当前版本新"
        val incoming = signers(archive)
        if (incoming.isEmpty() || incoming != signers(current)) return "安装包签名与当前应用不一致，已拒绝安装"
        return null
    }

    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()

    private fun signers(info: PackageInfo): Set<String> {
        val list = if (Build.VERSION.SDK_INT >= 28) {
            val signing = info.signingInfo ?: return emptySet()
            if (signing.hasMultipleSigners()) signing.apkContentsSigners else signing.signingCertificateHistory
        } else @Suppress("DEPRECATION") info.signatures
        return list.orEmpty().map { it.toCharsString() }.toSet()
    }

    fun canInstall(context: Context) =
        Build.VERSION.SDK_INT < 26 || context.packageManager.canRequestPackageInstalls()

    fun permissionIntent(context: Context) =
        Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))

    fun launch(activity: Activity, apk: File) {
        val uri = Uri.parse("content://${activity.packageName}.updates/${Uri.encode(apk.name)}")
        activity.startActivity(Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, APK)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
    }

    const val MIME = APK
}

/** 只读地提供 updates/ 下的安装包，供系统安装器通过 content:// 读取。 */
class UpdateApkProvider : ContentProvider() {
    override fun onCreate() = true

    private fun file(uri: Uri): File =
        AppUpdate.resolveName(context!!, uri.lastPathSegment) ?: throw FileNotFoundException(uri.toString())

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("只读")
        return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri) = AppUpdate.MIME

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val f = file(uri)
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns, 1).apply {
            addRow(columns.map { if (it == OpenableColumns.SIZE) f.length() else if (it == OpenableColumns.DISPLAY_NAME) f.name else null })
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) =
        throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) =
        throw UnsupportedOperationException()
}
