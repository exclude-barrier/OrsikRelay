package io.github.excludebarrier.orsikrelay.domain.run

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class RunServerStatusTest {
    @Test
    fun onlyDocumentedWireStatusesAreAccepted() {
        val expected = setOf(
            "queued", "running", "waiting_for_approval", "stopping",
            "completed", "failed", "cancelled", "interrupted", "unknown",
        )
        assertEquals(expected, RunServerStatus.entries.map { it.wireValue }.toSet())
        for (status in RunServerStatus.entries) {
            assertEquals(status, RunServerStatus.fromWire(status.wireValue))
        }
        for (invalid in listOf("", "RUNNING", "completed ", "canceled", "future")) {
            assertNull(RunServerStatus.fromWire(invalid))
        }
    }

    @Test
    fun terminalAndStopResponseFollowTheWireContract() {
        val terminal = setOf("completed", "failed", "cancelled", "interrupted")
        assertEquals(terminal, RunServerStatus.entries.filter { it.isTerminal }.map { it.wireValue }.toSet())
        assertEquals(
            terminal + "stopping",
            RunServerStatus.entries.filter { it.acknowledgesStop }.map { it.wireValue }.toSet(),
        )
    }
}
