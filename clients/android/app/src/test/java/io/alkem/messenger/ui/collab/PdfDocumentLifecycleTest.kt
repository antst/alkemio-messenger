package io.alkem.messenger.ui.collab

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class PdfDocumentLifecycleTest {

    @Test
    fun openPdfHandleSafelyClosesHandleWhenCancelledDuringIoOpen() = runBlocking {
        val openStarted = CountDownLatch(1)
        val releaseOpen = CountDownLatch(1)
        val openedCount = AtomicInteger(0)
        val closedCount = AtomicInteger(0)

        val job = launch(Dispatchers.Default) {
            openPdfHandleSafely(
                ioDispatcher = Dispatchers.IO,
                openHandle = {
                    openStarted.countDown()
                    check(releaseOpen.await(5, TimeUnit.SECONDS))
                    openedCount.incrementAndGet()
                    "fake-pdf-fd"
                },
                closeHandle = { handle ->
                    if (handle != null) {
                        closedCount.incrementAndGet()
                    }
                },
            )
        }

        // Wait until openHandle is actively running on Dispatchers.IO, then cancel the caller!
        assertTrue(openStarted.await(5, TimeUnit.SECONDS))
        job.cancel()
        releaseOpen.countDown()
        job.join()

        assertEquals("Handle must have been opened exactly once", 1, openedCount.get())
        assertEquals(
            "Handle opened during cancelled NonCancellable IO block must be closed immediately (zero FD leak)",
            1,
            closedCount.get(),
        )
    }

    @Test
    fun guardedPdfRendererReturnsNullAfterCloseAndClosesIdempotently() {
        val renderCalls = AtomicInteger(0)
        val closeCalls = AtomicInteger(0)
        val renderer = GuardedPdfRenderer(
            pageCount = 2,
            renderPageImpl = { idx ->
                renderCalls.incrementAndGet()
                "page-$idx"
            },
            closeImpl = { closeCalls.incrementAndGet() },
        )

        assertEquals("page-0", renderer.renderPage(0))
        assertEquals("page-1", renderer.renderPage(1))
        assertNull(renderer.renderPage(2))
        assertEquals(2, renderCalls.get())

        renderer.close()
        renderer.close()
        assertEquals("close() must be idempotent", 1, closeCalls.get())

        // Rendering after close must return null cleanly without throwing or invoking underlying renderer
        assertNull(renderer.renderPage(0))
        assertEquals(2, renderCalls.get())
    }
}
