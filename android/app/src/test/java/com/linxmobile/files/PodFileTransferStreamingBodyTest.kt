package com.linxmobile.files

import java.io.ByteArrayInputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InterruptedIOException
import okio.Buffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PodFileTransferStreamingBodyTest {
  @Test
  fun streamsSourceIntoSinkAndReportsProgress() {
    val payload = ByteArray(160 * 1024) { index -> (index % 251).toByte() }
    val progress = mutableListOf<Long>()
    val body =
        PodFileTransferModule.StreamingRequestBody(
            contentType = null,
            contentLength = payload.size.toLong(),
            inputStream = { ByteArrayInputStream(payload) },
            isCancelled = { false },
            onProgress = progress::add,
        )
    val sink = Buffer()

    body.writeTo(sink)

    assertArrayEquals(payload, sink.readByteArray())
    assertEquals(payload.size.toLong(), body.bytesTransferred)
    assertEquals(payload.size.toLong(), progress.last())
  }

  @Test
  fun cancellationStopsBeforeReadingTheSource() {
    var opened = false
    val body =
        PodFileTransferModule.StreamingRequestBody(
            contentType = null,
            contentLength = 8,
            inputStream = {
              opened = true
              ByteArrayInputStream(ByteArray(8))
            },
            isCancelled = { true },
            onProgress = {},
        )

    assertThrows(IOException::class.java) {
      body.writeTo(Buffer())
    }
    assertEquals(true, opened)
    assertEquals(0L, body.bytesTransferred)
  }

  @Test
  fun missingUploadSourceIsReportedAsAnIoFailure() {
    val body =
        PodFileTransferModule.StreamingRequestBody(
            contentType = null,
            contentLength = -1,
            inputStream = { throw FileNotFoundException("missing") },
            isCancelled = { false },
            onProgress = {},
        )

    val error =
        assertThrows(IOException::class.java) {
          body.writeTo(Buffer())
        }
    assertEquals("Unable to read the upload file", error.message)
  }

  @Test
  fun classifiesTimeoutSeparatelyFromCancellationAndNetworkFailures() {
    assertEquals(
        "E_TIMEOUT",
        PodFileTransferModule.classifyFailure(
            cancelled = false,
            error = InterruptedIOException("timeout"),
        ),
    )
    assertEquals(
        "E_CANCELLED",
        PodFileTransferModule.classifyFailure(
            cancelled = true,
            error = InterruptedIOException("timeout"),
        ),
    )
    assertEquals(
        "E_NETWORK",
        PodFileTransferModule.classifyFailure(
            cancelled = false,
            error = IOException("connection reset"),
        ),
    )
    assertEquals(
        "E_FILE",
        PodFileTransferModule.classifyFailure(
            cancelled = false,
            error = FileNotFoundException("missing"),
        ),
    )
  }
}
