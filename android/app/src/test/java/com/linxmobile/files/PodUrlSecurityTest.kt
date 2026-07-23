package com.linxmobile.files

import java.net.URI
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PodUrlSecurityTest {
  @Test
  fun acceptsSameOriginResourcesUnderPodRoot() {
    val url =
        PodUrlSecurity.requireScopedUrl(
            "https://pod.example:443/alice/files/report.md",
            "https://pod.example/alice/",
        )

    assertEquals(URI("https://pod.example:443/alice/files/report.md"), url)
  }

  @Test
  fun acceptsRootWithOrWithoutTrailingSlash() {
    PodUrlSecurity.requireScopedUrl(
        "https://pod.example/alice",
        "https://pod.example/alice",
    )
    PodUrlSecurity.requireScopedUrl(
        "https://pod.example/alice/",
        "https://pod.example/alice",
    )
  }

  @Test
  fun rejectsCrossOriginAndSiblingPrefixUrls() {
    assertInvalid("https://evil.example/alice/file.txt")
    assertInvalid("https://pod.example/alice-other/file.txt")
    assertInvalid("http://pod.example/alice/file.txt")
    assertInvalid("https://pod.example:444/alice/file.txt")
  }

  @Test
  fun rejectsPlainEncodedAndRepeatedlyEncodedTraversal() {
    assertInvalid("https://pod.example/alice/../secret.txt")
    assertInvalid("https://pod.example/alice/a/../b.txt")
    assertInvalid("https://pod.example/alice/%2e%2e/secret.txt")
    assertInvalid("https://pod.example/alice/%252e%252e/secret.txt")
    assertInvalid("https://pod.example/alice/folder%2fsecret.txt")
    assertInvalid("https://pod.example/alice/folder%5csecret.txt")
  }

  @Test
  fun rejectsCredentialsFragmentsAndInvalidPodRoots() {
    assertInvalid("https://user:password@pod.example/alice/file.txt")
    assertInvalid("https://pod.example/alice/file.txt#fragment")
    assertThrows(IllegalArgumentException::class.java) {
      PodUrlSecurity.requireScopedUrl(
          "https://pod.example/alice/file.txt",
          "https://pod.example/alice/?scope=files",
      )
    }
  }

  @Test
  fun exactResponseMustRemainOnTheRequestedResource() {
    val requested = URI("https://pod.example/alice/file.txt?version=1")
    val exact =
        PodUrlSecurity.requireExactResponseUrl(
            "https://pod.example:443/alice/file.txt?version=1",
            requested,
            POD_ROOT,
        )

    assertEquals("/alice/file.txt", exact.path)
    assertThrows(IllegalArgumentException::class.java) {
      PodUrlSecurity.requireExactResponseUrl(
          "https://pod.example/alice/other.txt?version=1",
          requested,
          POD_ROOT,
      )
    }
    assertThrows(IllegalArgumentException::class.java) {
      PodUrlSecurity.requireExactResponseUrl(
          "https://pod.example/alice/file.txt?version=2",
          requested,
          POD_ROOT,
      )
    }
    assertThrows(IllegalArgumentException::class.java) {
      PodUrlSecurity.requireExactResponseUrl(
          "https://pod.example/alice/file.txt?name=a&b",
          URI("https://pod.example/alice/file.txt?name=a%26b"),
          POD_ROOT,
      )
    }
  }

  private fun assertInvalid(candidate: String) {
    assertThrows(IllegalArgumentException::class.java) {
      PodUrlSecurity.requireScopedUrl(candidate, POD_ROOT)
    }
  }

  private companion object {
    const val POD_ROOT = "https://pod.example/alice/"
  }
}
