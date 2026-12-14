package com.streambox.streambox.spider

import org.junit.Assert.assertEquals
import org.junit.Test

class SpiderWebViewDirectoryTest {
    @Test fun serviceRecreationReusesDirectoryUntilProcessRestart() {
        val suffixes = mutableListOf<String>()
        val process = SpiderWebViewDirectory()
        process.configure { suffixes.add(it) }
        process.configure { error("WebView already created") }
        assertEquals(listOf("spider"), suffixes)

        SpiderWebViewDirectory().configure { suffixes.add(it) }
        assertEquals(listOf("spider", "spider"), suffixes)
    }
}
