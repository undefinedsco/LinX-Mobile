package com.linxmobile.files

import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableArray
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.WritableArray
import com.facebook.react.bridge.WritableMap
import com.facebook.react.module.annotations.ReactModule
import com.linxmobile.specs.NativePodFileTransferSpec
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Headers
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okio.BufferedSink

@ReactModule(name = PodFileTransferModule.NAME)
class PodFileTransferModule(
    private val context: ReactApplicationContext,
) : NativePodFileTransferSpec(context) {
  private data class Operation(
      val promise: Promise,
      val cancelled: AtomicBoolean = AtomicBoolean(false),
      @Volatile var call: Call? = null,
      @Volatile var destination: File? = null,
      @Volatile var lastProgressNanos: Long = 0L,
  )

  private val operations = ConcurrentHashMap<String, Operation>()
  private val transferDirectory: File by lazy {
    File(context.cacheDir, CACHE_DIRECTORY).apply { mkdirs() }
  }
  private val baseClient =
      OkHttpClient.Builder()
          .followRedirects(false)
          .followSslRedirects(false)
          .retryOnConnectionFailure(false)
          .build()

  override fun download(request: ReadableMap, promise: Promise) {
    val parsed =
        try {
          DownloadInput.from(request)
        } catch (error: Exception) {
          promise.reject(ERROR_VALIDATION, error.message, error)
          return
        }

    val operation = Operation(promise)
    if (operations.putIfAbsent(parsed.requestId, operation) != null) {
      promise.reject(ERROR_DUPLICATE_REQUEST, "A transfer with this request ID is already active.")
      return
    }

    val destination =
        try {
          createDownloadDestination(parsed.suggestedFileName)
        } catch (error: Exception) {
          operations.remove(parsed.requestId, operation)
          promise.reject(ERROR_FILE, "Unable to create a protected temporary file.", error)
          return
        }
    operation.destination = destination

    val call =
        baseClient
            .newBuilder()
            .callTimeout(parsed.timeoutMs, TimeUnit.MILLISECONDS)
            .build()
            .newCall(
                Request.Builder()
                    .url(parsed.url.toURL())
                    .headers(parsed.headers)
                    .get()
                    .build()
            )
    operation.call = call
    call.enqueue(
        object : Callback {
          override fun onFailure(call: Call, error: IOException) {
            destination.delete()
            finishWithFailure(parsed.requestId, operation, promise, error)
          }

          override fun onResponse(call: Call, response: Response) {
            response.use {
              if (operation.cancelled.get()) {
                destination.delete()
                finishWithCancellation(parsed.requestId, operation, promise)
                return
              }
              if (
                  !validateResponse(
                      parsed.requestId,
                      operation,
                      promise,
                      response,
                      parsed.url,
                      parsed.podRoot,
                  )
              ) {
                destination.delete()
                return
              }

              if (!response.isSuccessful) {
                destination.delete()
                finishWithResult(
                    parsed.requestId,
                    operation,
                    promise,
                    response,
                    null,
                    0L,
                )
                return
              }

              try {
                val body =
                    response.body
                        ?: throw IOException("Download response did not include a body.")
                val total = body.contentLength()
                var transferred = 0L
                body.byteStream().use { input ->
                  destination.outputStream().buffered().use { output ->
                    val buffer = ByteArray(BUFFER_SIZE)
                    while (true) {
                      if (operation.cancelled.get()) {
                        throw TransferCancelledException()
                      }
                      val count = input.read(buffer)
                      if (count < 0) {
                        break
                      }
                      output.write(buffer, 0, count)
                      transferred += count
                      emitProgress(operation, parsed.requestId, transferred, total)
                    }
                  }
                }
                if (transferred == 0L) {
                  emitProgress(operation, parsed.requestId, transferred, total)
                }
                finishWithResult(
                    parsed.requestId,
                    operation,
                    promise,
                    response,
                    destination.toURI().toString(),
                    transferred,
                )
              } catch (error: TransferCancelledException) {
                destination.delete()
                finishWithCancellation(parsed.requestId, operation, promise)
              } catch (error: Exception) {
                destination.delete()
                finishWithFailure(parsed.requestId, operation, promise, error)
              }
            }
          }
        }
    )
  }

  override fun upload(request: ReadableMap, promise: Promise) {
    val parsed =
        try {
          UploadInput.from(context, request)
        } catch (error: UploadFileException) {
          promise.reject(ERROR_FILE, error.message, error)
          return
        } catch (error: Exception) {
          promise.reject(ERROR_VALIDATION, error.message, error)
          return
        }

    val operation = Operation(promise)
    if (operations.putIfAbsent(parsed.requestId, operation) != null) {
      promise.reject(ERROR_DUPLICATE_REQUEST, "A transfer with this request ID is already active.")
      return
    }

    val requestBody =
        StreamingRequestBody(
            contentType = parsed.contentType,
            contentLength = parsed.contentLength,
            inputStream = parsed.openInputStream,
            isCancelled = operation.cancelled::get,
            onProgress = { bytes ->
              emitProgress(operation, parsed.requestId, bytes, parsed.contentLength)
            },
        )
    val call =
        baseClient
            .newBuilder()
            .callTimeout(parsed.timeoutMs, TimeUnit.MILLISECONDS)
            .build()
            .newCall(
                Request.Builder()
                    .url(parsed.url.toURL())
                    .headers(parsed.headers)
                    .put(requestBody)
                    .build()
            )
    operation.call = call
    call.enqueue(
        object : Callback {
          override fun onFailure(call: Call, error: IOException) {
            finishWithFailure(parsed.requestId, operation, promise, error)
          }

          override fun onResponse(call: Call, response: Response) {
            response.use {
              if (operation.cancelled.get()) {
                finishWithCancellation(parsed.requestId, operation, promise)
                return
              }
              if (
                  !validateResponse(
                      parsed.requestId,
                      operation,
                      promise,
                      response,
                      parsed.url,
                      parsed.podRoot,
                  )
              ) {
                return
              }
              if (requestBody.bytesTransferred == 0L) {
                emitProgress(
                    operation,
                    parsed.requestId,
                    requestBody.bytesTransferred,
                    parsed.contentLength,
                )
              }
              finishWithResult(
                  parsed.requestId,
                  operation,
                  promise,
                  response,
                  null,
                  requestBody.bytesTransferred,
              )
            }
          }
        }
    )
  }

  override fun cancel(requestId: String) {
    operations[requestId]?.let { operation ->
      operation.cancelled.set(true)
      operation.call?.cancel()
    }
  }

  override fun removeTemporaryFile(localUri: String, promise: Promise) {
    try {
      val file = requireManagedFile(localUri)
      promise.resolve(!file.exists() || file.delete())
    } catch (error: Exception) {
      promise.reject(ERROR_VALIDATION, error.message, error)
    }
  }

  override fun inspectTemporaryFile(localUri: String, maxTextBytes: Double, promise: Promise) {
    try {
      require(maxTextBytes.isFinite() && maxTextBytes >= 0.0 && maxTextBytes <= 10.0 * 1024.0 * 1024.0) {
        "Temporary file text limit is invalid"
      }
      val file = requireManagedFile(localUri)
      require(file.isFile && file.canRead()) { "Temporary file is unavailable" }
      var hash = 2166136261u
      file.inputStream().buffered().use { input ->
        val buffer = ByteArray(BUFFER_SIZE)
        while (true) {
          val count = input.read(buffer)
          if (count < 0) break
          for (index in 0 until count) {
            hash = (hash xor buffer[index].toUByte().toUInt()) * 16777619u
          }
        }
      }
      val encoded = hash.toString(36).padStart(7, '0')
      val result = Arguments.createMap().apply {
        putString("sourceHash", "fnv1a-$encoded")
        putDouble("byteCount", file.length().toDouble())
        if (maxTextBytes > 0.0 && file.length() <= maxTextBytes.toLong()) {
          putString("text", file.readText(Charsets.UTF_8))
        }
      }
      promise.resolve(result)
    } catch (error: Exception) {
      promise.reject(ERROR_FILE, "Unable to inspect the temporary source file.", error)
    }
  }

  override fun clearTemporaryFiles(promise: Promise) {
    try {
      val activeDestinations =
          operations.values
              .mapNotNull { operation -> operation.destination?.canonicalPath }
              .toSet()
      var deleted = 0
      transferDirectory.listFiles()?.forEach { file ->
        if (
            file.isFile &&
                file.canonicalPath !in activeDestinations &&
                file.delete()
        ) {
          deleted += 1
        }
      }
      promise.resolve(deleted)
    } catch (error: Exception) {
      promise.reject(ERROR_FILE, "Unable to clear temporary transfer files.", error)
    }
  }

  override fun enumerateDirectory(directoryUri: String, promise: Promise) {
    try {
      val treeUri = Uri.parse(directoryUri)
      require(treeUri.scheme == "content") { "Directory import requires a content tree URI." }
      val rootDocumentId = DocumentsContract.getTreeDocumentId(treeUri)
      val rootName = queryDocumentName(treeUri, rootDocumentId) ?: "Imported Folder"
      val result = Arguments.createArray()
      val visited = mutableSetOf<String>()

      fun walk(documentId: String, relativeDirectory: String) {
        if (!visited.add(documentId)) return
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, documentId)
        context.contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
          val idIndex = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
          val nameIndex = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
          val mimeIndex = cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
          val sizeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
          while (cursor.moveToNext()) {
            val childId = cursor.getString(idIndex)
            val name = cursor.getString(nameIndex) ?: continue
            if (name.isBlank() || name == "." || name == ".." || name.contains('/') || name.contains('\\')) continue
            val mimeType = cursor.getString(mimeIndex)
            val relative = if (relativeDirectory.isEmpty()) name else "$relativeDirectory/$name"
            if (mimeType == DocumentsContract.Document.MIME_TYPE_DIR) {
              walk(childId, relative)
              continue
            }
            val documentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
            val entry = Arguments.createMap().apply {
              putString("localUri", documentUri.toString())
              putString("relativePath", "$rootName/$relative")
              putString("name", name)
              if (!mimeType.isNullOrBlank()) putString("mimeType", mimeType)
              if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) putDouble("byteCount", cursor.getLong(sizeIndex).toDouble())
            }
            result.pushMap(entry)
            check(result.size() <= 10000) { "The selected directory contains more than 10,000 files." }
          }
        }
      }

      walk(rootDocumentId, "")
      promise.resolve(result)
    } catch (error: Exception) {
      promise.reject(ERROR_FILE, "Unable to enumerate the selected directory.", error)
    }
  }

  private fun queryDocumentName(treeUri: Uri, documentId: String): String? {
    val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)
    return context.contentResolver.query(
        uri,
        arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
        null,
        null,
        null,
    )?.use { cursor ->
      if (!cursor.moveToFirst()) null
      else cursor.getString(cursor.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DISPLAY_NAME))
    }
  }

  override fun invalidate() {
    operations.values.forEach { operation ->
      operation.cancelled.set(true)
      operation.call?.cancel()
      operation.promise.reject(ERROR_CANCELLED, "Transfer was cancelled.")
    }
    operations.clear()
    super.invalidate()
  }

  private fun emitProgress(
      operation: Operation,
      requestId: String,
      bytesTransferred: Long,
      totalBytes: Long,
  ) {
    val now = System.nanoTime()
    val isFinal = totalBytes >= 0L && bytesTransferred >= totalBytes
    if (
        !isFinal &&
            operation.lastProgressNanos != 0L &&
            now - operation.lastProgressNanos < PROGRESS_INTERVAL_NANOS
    ) {
      return
    }
    operation.lastProgressNanos = now
    val event =
        Arguments.createMap().apply {
          putString("requestId", requestId)
          putDouble("bytesTransferred", bytesTransferred.toDouble())
          putDouble("totalBytes", totalBytes.toDouble())
        }
    emitOnTransferProgress(event)
  }

  private fun finishWithResult(
      requestId: String,
      operation: Operation,
      promise: Promise,
      response: Response,
      localUri: String?,
      bytesTransferred: Long,
  ) {
    if (!operations.remove(requestId, operation)) {
      return
    }
    val result =
        Arguments.createMap().apply {
          putDouble("status", response.code.toDouble())
          putArray("headers", response.headers.toWritableArray())
          putString("finalUrl", response.request.url.toString())
          if (localUri != null) {
            putString("localUri", localUri)
          }
          putDouble("bytesTransferred", bytesTransferred.toDouble())
        }
    promise.resolve(result)
  }

  private fun finishWithFailure(
      requestId: String,
      operation: Operation,
      promise: Promise,
      error: Exception,
  ) {
    if (!operations.remove(requestId, operation)) {
      return
    }
    when (classifyFailure(operation.cancelled.get(), error)) {
      ERROR_CANCELLED ->
          promise.reject(ERROR_CANCELLED, "Transfer was cancelled.")
      ERROR_TIMEOUT ->
          promise.reject(ERROR_TIMEOUT, "File transfer timed out.", error)
      ERROR_FILE ->
          promise.reject(ERROR_FILE, "Unable to read the upload file.", error)
      else ->
          promise.reject(ERROR_NETWORK, "File transfer failed.", error)
    }
  }

  private fun validateResponse(
      requestId: String,
      operation: Operation,
      promise: Promise,
      response: Response,
      requestedUrl: java.net.URI,
      podRoot: String,
  ): Boolean {
    val error =
        try {
          require(response.priorResponse == null) {
            "Transfer client followed an HTTP redirect"
          }
          PodUrlSecurity.requireExactResponseUrl(
              response.request.url.toString(),
              requestedUrl,
              podRoot,
          )
          null
        } catch (validationError: Exception) {
          validationError
        }
    if (error == null) {
      return true
    }
    if (operations.remove(requestId, operation)) {
      promise.reject(ERROR_VALIDATION, error.message, error)
    }
    return false
  }

  private fun finishWithCancellation(
      requestId: String,
      operation: Operation,
      promise: Promise,
  ) {
    if (operations.remove(requestId, operation)) {
      promise.reject(ERROR_CANCELLED, "Transfer was cancelled.")
    }
  }

  private fun createDownloadDestination(suggestedFileName: String): File {
    require(
        suggestedFileName.isNotBlank() &&
            suggestedFileName != "." &&
            suggestedFileName != ".." &&
            !suggestedFileName.contains('/') &&
            !suggestedFileName.contains('\\') &&
            !suggestedFileName.contains('\u0000')
    ) {
      "Suggested file name is invalid"
    }
    check(transferDirectory.exists() || transferDirectory.mkdirs()) {
      "Unable to create transfer cache"
    }
    return File(transferDirectory, "${UUID.randomUUID()}-$suggestedFileName")
  }

  private fun requireManagedFile(localUri: String): File {
    val uri = Uri.parse(localUri)
    require(uri.scheme == "file") { "Only managed file URLs can be removed" }
    val file = File(requireNotNull(uri.path) { "Managed file URL is invalid" }).canonicalFile
    val root = transferDirectory.canonicalFile
    require(file.path.startsWith(root.path + File.separator)) {
      "File is outside the managed transfer cache"
    }
    return file
  }

  private class TransferCancelledException : IOException("Transfer was cancelled")

  private class UploadSourceException(cause: Throwable) :
      IOException("Unable to read the upload file", cause)

  private class UploadFileException(message: String, cause: Throwable? = null) :
      IOException(message, cause)

  internal class StreamingRequestBody(
      private val contentType: MediaType?,
      private val contentLength: Long,
      private val inputStream: () -> InputStream,
      private val isCancelled: () -> Boolean,
      private val onProgress: (Long) -> Unit,
  ) : RequestBody() {
    @Volatile var bytesTransferred: Long = 0L
      private set

    override fun contentType(): MediaType? = contentType

    override fun contentLength(): Long = contentLength

    override fun writeTo(sink: BufferedSink) {
      try {
        inputStream().buffered().use { input ->
          val buffer = ByteArray(BUFFER_SIZE)
          while (true) {
            if (isCancelled()) {
              throw TransferCancelledException()
            }
            val count = input.read(buffer)
            if (count < 0) {
              break
            }
            sink.write(buffer, 0, count)
            bytesTransferred += count
            onProgress(bytesTransferred)
          }
        }
      } catch (error: TransferCancelledException) {
        throw error
      } catch (error: FileNotFoundException) {
        throw UploadSourceException(error)
      } catch (error: SecurityException) {
        throw UploadSourceException(error)
      } catch (error: RuntimeException) {
        throw UploadSourceException(error)
      }
    }
  }

  private data class DownloadInput(
      val requestId: String,
      val url: java.net.URI,
      val headers: Headers,
      val suggestedFileName: String,
      val timeoutMs: Long,
      val podRoot: String,
  ) {
    companion object {
      fun from(request: ReadableMap): DownloadInput {
        val requestId = request.requiredString("requestId")
        requireValidRequestId(requestId)
        val podRoot = request.requiredString("podRoot")
        val url =
            PodUrlSecurity.requireScopedUrl(
                request.requiredString("url"),
                podRoot,
            )
        return DownloadInput(
            requestId = requestId,
            url = url,
            headers = request.requiredArray("headers").toHeaders(podRoot),
            suggestedFileName = request.requiredString("suggestedFileName"),
            timeoutMs = request.requiredTimeout(),
            podRoot = podRoot,
        )
      }
    }
  }

  private data class UploadInput(
      val requestId: String,
      val url: java.net.URI,
      val headers: Headers,
      val timeoutMs: Long,
      val contentType: MediaType?,
      val contentLength: Long,
      val openInputStream: () -> InputStream,
      val podRoot: String,
  ) {
    companion object {
      fun from(context: ReactApplicationContext, request: ReadableMap): UploadInput {
        val requestId = request.requiredString("requestId")
        requireValidRequestId(requestId)
        val podRoot = request.requiredString("podRoot")
        val url =
            PodUrlSecurity.requireScopedUrl(
                request.requiredString("url"),
                podRoot,
            )
        val headers = request.requiredArray("headers").toHeaders(podRoot)
        val localUri = requireUploadUri(request.requiredString("localUri"))
        val contentType = headers["Content-Type"]?.toMediaTypeOrNull()
        val contentLength = contentLength(context, localUri)
        val openInputStream = {
          when (localUri.scheme) {
            "content" ->
                context.contentResolver.openInputStream(localUri)
                    ?: throw FileNotFoundException("Unable to open upload content")
            else -> File(requireNotNull(localUri.path)).inputStream()
          }
        }
        return UploadInput(
            requestId = requestId,
            url = url,
            headers = headers,
            timeoutMs = request.requiredTimeout(),
            contentType = contentType,
            contentLength = contentLength,
            openInputStream = openInputStream,
            podRoot = podRoot,
        )
      }

      private fun contentLength(context: ReactApplicationContext, uri: Uri): Long {
        if (uri.scheme == "file") {
          return File(requireNotNull(uri.path)).length()
        }
        var cursor: Cursor? = null
        return try {
          cursor =
              context.contentResolver.query(
                  uri,
                  arrayOf(OpenableColumns.SIZE),
                  null,
                  null,
                  null,
              )
          if (cursor != null && cursor.moveToFirst()) {
            val index = cursor.getColumnIndex(OpenableColumns.SIZE)
            if (index >= 0 && !cursor.isNull(index)) cursor.getLong(index) else -1L
          } else {
            -1L
          }
        } catch (error: SecurityException) {
          throw UploadFileException("Upload content is unavailable", error)
        } catch (error: RuntimeException) {
          throw UploadFileException("Unable to inspect upload content", error)
        } finally {
          cursor?.close()
        }
      }

      private fun requireUploadUri(value: String): Uri {
        val uri = Uri.parse(value)
        require(uri.fragment == null) { "Upload URI must not contain a fragment" }
        when (uri.scheme) {
          "content" -> {
            require(!uri.authority.isNullOrBlank()) {
              "Content upload URI must include a provider"
            }
          }
          "file" -> {
            require(uri.authority.isNullOrBlank() && uri.query == null) {
              "File upload URI must be a local absolute file URL"
            }
            val source = File(requireNotNull(uri.path) { "Upload file URL is invalid" })
            if (!source.isAbsolute || !source.isFile || !source.canRead()) {
              throw UploadFileException("Upload file is unavailable")
            }
          }
          else -> throw IllegalArgumentException("Upload URI must use content:// or file://")
        }
        return uri
      }
    }
  }

  companion object {
    const val NAME = "PodFileTransfer"

    private const val CACHE_DIRECTORY = "linx-pod-file-transfers"
    private const val BUFFER_SIZE = 64 * 1024
    private const val PROGRESS_INTERVAL_NANOS = 100_000_000L
    private const val ERROR_VALIDATION = "E_VALIDATION"
    private const val ERROR_DUPLICATE_REQUEST = "E_DUPLICATE_REQUEST"
    private const val ERROR_CANCELLED = "E_CANCELLED"
    private const val ERROR_TIMEOUT = "E_TIMEOUT"
    private const val ERROR_NETWORK = "E_NETWORK"
    private const val ERROR_FILE = "E_FILE"
    private val requestIdPattern = Regex("^[A-Za-z0-9._-]{1,128}$")
    private val headerNamePattern = Regex("^[!#$%&'*+\\-.^_`|~0-9A-Za-z]+$")
    private val managedHeaders =
        setOf("host", "content-length", "transfer-encoding", "connection")

    internal fun classifyFailure(cancelled: Boolean, error: Throwable): String =
        when {
          cancelled -> ERROR_CANCELLED
          error.isTimeout() -> ERROR_TIMEOUT
          error.hasUploadSourceCause() -> ERROR_FILE
          else -> ERROR_NETWORK
        }

    private fun requireValidRequestId(requestId: String) {
      require(requestIdPattern.matches(requestId)) { "Transfer request ID is invalid" }
    }

    private fun ReadableMap.requiredString(name: String): String {
      require(hasKey(name) && !isNull(name)) { "$name is required" }
      return requireNotNull(getString(name)) { "$name must be a string" }
    }

    private fun ReadableMap.requiredArray(name: String): ReadableArray {
      require(hasKey(name) && !isNull(name)) { "$name is required" }
      return requireNotNull(getArray(name)) { "$name must be an array" }
    }

    private fun ReadableMap.requiredTimeout(): Long {
      require(hasKey("timeoutMs") && !isNull("timeoutMs")) { "timeoutMs is required" }
      val value = getDouble("timeoutMs")
      require(value.isFinite() && value >= 1_000.0 && value <= 3_600_000.0) {
        "Transfer timeout must be between 1 second and 1 hour"
      }
      return value.toLong()
    }

    private fun ReadableArray.toHeaders(podRoot: String): Headers {
      val builder = Headers.Builder()
      for (index in 0 until size()) {
        val header = requireNotNull(getMap(index)) { "HTTP header must be an object" }
        val name = header.requiredString("name")
        val value = header.requiredString("value")
        require(headerNamePattern.matches(name) && !value.contains('\r') && !value.contains('\n')) {
          "HTTP header is invalid"
        }
        require(name.lowercase() !in managedHeaders) { "$name is managed by the transfer client" }
        if (name.equals("Destination", ignoreCase = true)) {
          PodUrlSecurity.requireScopedUrl(value, podRoot)
        }
        builder.add(name, value)
      }
      return builder.build()
    }

    private fun Headers.toWritableArray(): WritableArray {
      val result = Arguments.createArray()
      for (index in 0 until size) {
        val header: WritableMap =
            Arguments.createMap().apply {
              putString("name", name(index))
              putString("value", value(index))
            }
        result.pushMap(header)
      }
      return result
    }

    private fun Throwable.hasUploadSourceCause(): Boolean {
      var candidate: Throwable? = this
      while (candidate != null) {
        if (
            candidate is UploadSourceException ||
                candidate is FileNotFoundException ||
                candidate is SecurityException
        ) {
          return true
        }
        candidate = candidate.cause
      }
      return false
    }

    private fun Throwable.isTimeout(): Boolean {
      var candidate: Throwable? = this
      while (candidate != null) {
        if (
            candidate is InterruptedIOException &&
                candidate.message?.contains("timeout", ignoreCase = true) == true
        ) {
          return true
        }
        candidate = candidate.cause
      }
      return false
    }
  }
}
