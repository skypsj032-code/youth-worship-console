package org.logosworship.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

internal class AppUpdaterBridge(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val worker = Executors.newSingleThreadExecutor()
    private val channel = MethodChannel(messenger, "logosworship/updater")

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppBuildInfo" -> {
                    @Suppress("DEPRECATION")
                    val info = activity.packageManager.getPackageInfo(activity.packageName, 0)
                    @Suppress("DEPRECATION")
                    val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
                    result.success(mapOf("versionName" to info.versionName, "versionCode" to code))
                }
                "getCacheDirPath" -> result.success(activity.cacheDir.absolutePath)
                "sha256File" -> {
                    val path = call.argument<String>("path")
                    worker.execute {
                        val hash = runCatching {
                            val file = safeCacheFile(path) ?: return@runCatching null
                            val digest = MessageDigest.getInstance("SHA-256")
                            val buffer = ByteArray(64 * 1024)
                            file.inputStream().use { input ->
                                while (true) {
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    digest.update(buffer, 0, n)
                                }
                            }
                            digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                        }.getOrNull()
                        activity.runOnUiThread { result.success(hash) }
                    }
                }
                "canInstallPackages" -> result.success(canInstall())
                "openInstallPermissionSettings" -> result.success(
                    Build.VERSION.SDK_INT >= 26 && start(Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.fromParts("package", activity.packageName, null)
                    ))
                )
                "installApkFile" -> result.success(install(call.argument<String>("path")))
                "openExternalUrl" -> {
                    val uri = Uri.parse(call.argument<String>("url").orEmpty())
                    result.success(uri.scheme == "https" && !uri.host.isNullOrEmpty() &&
                        uri.userInfo == null && start(Intent(Intent.ACTION_VIEW, uri)))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun safeCacheFile(path: String?): File? = runCatching {
        if (path.isNullOrBlank()) return@runCatching null
        val cache = activity.cacheDir.canonicalFile
        val root = File(cache, "updates")
        if (root.canonicalFile != root) return@runCatching null
        val requested = File(path).absoluteFile
        val file = requested.canonicalFile
        file.takeIf {
            it == requested && it.parentFile == root && it.extension == "apk" && it.isFile
        }
    }.getOrNull()

    private fun canInstall() = Build.VERSION.SDK_INT < 26 ||
        activity.packageManager.canRequestPackageInstalls()

    private fun install(path: String?): String = runCatching {
        val file = safeCacheFile(path) ?: return@runCatching "unavailable"
        @Suppress("DEPRECATION")
        val archive = activity.packageManager.getPackageArchiveInfo(file.path, 0)
        if (archive?.packageName != activity.packageName) return@runCatching "unavailable"
        if (!canInstall()) return@runCatching "permission"
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
        if (start(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        })) "started" else "fallback"
    }.getOrDefault("fallback")

    private fun start(intent: Intent): Boolean = runCatching {
        activity.startActivity(intent)
        true
    }.getOrDefault(false)

    fun close() {
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }
}
