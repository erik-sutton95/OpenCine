package com.opencapture.opencine.cameracontrols

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import com.opencapture.monitorui.TeleprompterImportFailure
import com.opencapture.monitorui.TeleprompterScriptImportException
import com.opencapture.monitorui.MonitorTeleprompterCopy
import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import com.opencapture.monitorui.TeleprompterScript
import com.opencapture.monitorui.TeleprompterScriptImport
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Bounded document and HTTPS import. Hosts select the network action for their camera session. */
public object MonitorTeleprompterImport {
    internal suspend fun document(resolver: ContentResolver, uri: Uri): TeleprompterScript = withContext(Dispatchers.IO) {
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (column >= 0 && cursor.moveToFirst()) cursor.getString(column) else null
        } ?: uri.lastPathSegment ?: "script.txt"
        val bytes = resolver.openInputStream(uri)?.use { readBounded(it) }
            ?: throw IllegalArgumentException("The selected script could not be opened.")
        TeleprompterScriptImport.decode(bytes, name, contentType = resolver.getType(uri))
    }

    /** Uses a validated internet network for this download, preserving the process's camera Wi-Fi binding. */
    @androidx.annotation.RequiresPermission(android.Manifest.permission.ACCESS_NETWORK_STATE)
    @Suppress("DEPRECATION")
    public suspend fun remoteOnInternet(context: Context, value: String): TeleprompterScript = withContext(Dispatchers.IO) {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
            ?: throw TeleprompterScriptImportException(TeleprompterImportFailure.OFFLINE)
        val route = (listOfNotNull(connectivity.activeNetwork) + connectivity.allNetworks).distinct().firstOrNull {
            val capabilities = connectivity.getNetworkCapabilities(it)
            capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true &&
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        } ?: throw TeleprompterScriptImportException(TeleprompterImportFailure.OFFLINE)
        remote(value) { url -> route.openConnection(URI(url).toURL()) as HttpURLConnection }
    }

    /** Fetches with the host's network connection for the initial HTTPS URL and all redirects. */
    public suspend fun remote(value: String,
        connectionFactory: (String) -> HttpURLConnection = { URI(it).toURL().openConnection() as HttpURLConnection },
    ): TeleprompterScript = withContext(Dispatchers.IO) {
        val initial = TeleprompterScriptImport.link(value)
        var address = initial
        repeat(6) { redirects ->
            currentCoroutineContext().ensureActive()
            val connection = connectionFactory(address)
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 15_000
            connection.setRequestProperty("Accept", "text/plain, text/markdown")
            val cancellation = launch(start = CoroutineStart.UNDISPATCHED) { try { awaitCancellation() } finally { connection.disconnect() } }
            try {
                val status = connection.responseCode
                if (status in setOf(301, 302, 303, 307, 308)) {
                    if (redirects >= 5) throw TeleprompterScriptImportException(TeleprompterImportFailure.RESPONSE)
                    val destination = connection.getHeaderField("Location")
                        ?: throw TeleprompterScriptImportException(TeleprompterImportFailure.RESPONSE)
                    address = TeleprompterScriptImport.link(URI(address).resolve(destination).toString())
                } else {
                    if (status !in 200..299) throw TeleprompterScriptImportException(TeleprompterImportFailure.RESPONSE)
                    if (connection.contentLengthLong > TeleprompterScriptImport.MAXIMUM_BYTES) throw TeleprompterScriptImportException(TeleprompterImportFailure.TOO_LARGE)
                    val bytes = connection.inputStream.use { readBounded(it) }
                    return@withContext TeleprompterScriptImport.decode(bytes,
                        URI(address).path.substringAfterLast('/').ifBlank { MonitorTeleprompterCopy.script }, initial, connection.contentType)
                }
            } catch (failure: Exception) {
                currentCoroutineContext().ensureActive()
                throw failure
            } finally { cancellation.cancel(); connection.disconnect() }
        }
        throw TeleprompterScriptImportException(TeleprompterImportFailure.RESPONSE)
    }

    private suspend fun readBounded(input: InputStream): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            currentCoroutineContext().ensureActive()
            val count = input.read(buffer)
            if (count < 0) break
            if (output.size() + count > TeleprompterScriptImport.MAXIMUM_BYTES) throw TeleprompterScriptImportException(TeleprompterImportFailure.TOO_LARGE)
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }
}
