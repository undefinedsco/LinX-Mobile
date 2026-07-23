package com.linxmobile.files

import java.net.URI

internal object PodUrlSecurity {
  private val encodedTraversal = Regex("%(?:25)*(?:2e|2f|5c)", RegexOption.IGNORE_CASE)

  fun requireScopedUrl(candidate: String, podRoot: String): URI {
    require(!encodedTraversal.containsMatchIn(candidate)) {
      "Pod URL contains encoded traversal characters"
    }
    require(!encodedTraversal.containsMatchIn(podRoot)) {
      "Pod root contains encoded traversal characters"
    }

    val target = parseHttpUri(candidate, "Pod URL")
    val root = parseHttpUri(podRoot, "Pod root")
    require(root.rawQuery == null) { "Pod root must not contain a query" }

    require(target.scheme.equals(root.scheme, ignoreCase = true)) {
      "Pod URL must have the same origin as the Pod root"
    }
    require(target.host.equals(root.host, ignoreCase = true)) {
      "Pod URL must have the same origin as the Pod root"
    }
    require(effectivePort(target) == effectivePort(root)) {
      "Pod URL must have the same origin as the Pod root"
    }

    val targetPath = target.path.orEmpty().ifEmpty { "/" }
    val rootPath = root.path.orEmpty().ifEmpty { "/" }
    require(!targetPath.contains('\\') && !rootPath.contains('\\')) {
      "Pod URL contains an invalid path separator"
    }
    require(!containsDotSegment(targetPath) && !containsDotSegment(rootPath)) {
      "Pod URL contains a traversal path segment"
    }

    val rootContainer = if (rootPath.endsWith('/')) rootPath else "$rootPath/"
    require(
        targetPath == rootPath ||
            targetPath == rootContainer.dropLast(1) ||
            targetPath.startsWith(rootContainer)
    ) {
      "Pod URL is outside the authenticated Pod root"
    }

    return target
  }

  fun requireExactResponseUrl(candidate: String, requestedUrl: URI, podRoot: String): URI {
    val responseUrl = requireScopedUrl(candidate, podRoot)
    require(sameResource(responseUrl, requestedUrl)) {
      "Transfer response URL did not match the requested resource"
    }
    return responseUrl
  }

  private fun parseHttpUri(value: String, label: String): URI {
    val uri =
        try {
          URI(value)
        } catch (error: Exception) {
          throw IllegalArgumentException("$label is invalid", error)
        }

    require(uri.isAbsolute && (uri.scheme == "https" || uri.scheme == "http")) {
      "$label must use HTTP or HTTPS"
    }
    require(!uri.host.isNullOrBlank()) { "$label must include a host" }
    require(uri.rawUserInfo == null && uri.rawFragment == null) {
      "$label must not contain user information or a fragment"
    }
    return uri
  }

  private fun effectivePort(uri: URI): Int =
      when {
        uri.port >= 0 -> uri.port
        uri.scheme.equals("https", ignoreCase = true) -> 443
        else -> 80
      }

  private fun sameResource(left: URI, right: URI): Boolean =
      left.scheme.equals(right.scheme, ignoreCase = true) &&
          left.host.equals(right.host, ignoreCase = true) &&
          effectivePort(left) == effectivePort(right) &&
          normalizedPath(left) == normalizedPath(right) &&
          left.rawQuery == right.rawQuery

  private fun normalizedPath(uri: URI): String = uri.path.orEmpty().ifEmpty { "/" }

  private fun containsDotSegment(path: String): Boolean =
      path.split('/').any { segment -> segment == "." || segment == ".." }
}
