package com.macbridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GitHubUpdatesTest {
    @Test fun onlyNewerStableVersionsAreOffered() {
        assertTrue(GitHubUpdates.isNewer("v1.1.0", "1.0.12"))
        assertTrue(GitHubUpdates.isNewer("v1.10.0", "1.9.9"))
        for (tag in listOf("v1.0.12", "v1.0.8", "v1.1.0-beta.1", "latest", "v2.000.0", "v2.1.999999999999")) {
            assertFalse(tag, GitHubUpdates.isNewer(tag, "1.0.12"))
        }
    }
}
