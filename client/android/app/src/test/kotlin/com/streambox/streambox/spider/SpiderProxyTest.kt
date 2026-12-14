package com.streambox.streambox.spider

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.InputStream
import java.io.SequenceInputStream
import java.net.Socket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.URI

class SpiderProxyTest {
    private fun request(prefix: String, failure: Exception? = null): Socket {
        val end = object : InputStream() {
            override fun read(): Int {
                if (failure != null) throw failure
                return -1
            }
        }
        return object : Socket() {
            override fun getInputStream() = SequenceInputStream(prefix.byteInputStream(), end)
        }
    }

    @Test fun readFailuresStayInsideWorkerAndCloseSocket() {
        SpiderProxy { _, _ -> error("incomplete request reached plugin") }.use { proxy ->
            val path = URI(proxy.origin).path + "site/${"a".repeat(64)}/proxy"
            val line = "GET $path HTTP/1.1\r\n"
            val sockets = listOf(
                request("GET ", SocketTimeoutException()),
                request(line + "Range: bytes=", SocketTimeoutException()),
                request(line, SocketException("reset")),
            )
            for (socket in sockets) {
                proxy.serve(socket)
                assertTrue(socket.isClosed)
            }
        }
    }

    @Test fun invalidOrOpaqueRequestTargetDoesNotEscapeWorker() {
        SpiderProxy { _, _ -> error("invalid request reached plugin") }.use { proxy ->
            for (target in listOf("/%ZZ", "urn:opaque")) {
                val socket = request("GET $target HTTP/1.1\r\n\r\n")
                proxy.serve(socket)
                assertTrue(socket.isClosed)
            }
        }
    }
}
