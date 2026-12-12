package io.github.excludebarrier.orsikrelay.data.run

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.excludebarrier.orsikrelay.domain.run.RunLease
import java.io.File
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AtomicRunLeaseStoreTest {
    @Test
    fun migrationSurvivesReopeningAndClearMasksTheLegacyRecord() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val name = "lease-test-${UUID.randomUUID()}"
        val legacy = SharedPreferencesRunLeaseStore(context, name)
        val oldLease = RunLease("p", "s", "old-run")
        try {
            legacy.save(oldLease)
            assertEquals(oldLease, AtomicRunLeaseStore(context, legacy, name).load())
            assertNull(legacy.load())

            val reopened = AtomicRunLeaseStore(context, legacy, name)
            assertEquals(oldLease, reopened.load())
            val current = RunLease("p", "s", "current-run")
            reopened.save(current)
            assertEquals(current, AtomicRunLeaseStore(context, legacy, name).load())
            reopened.clear()

            // Simulate an old copy left behind by a crash or a downgrade.
            legacy.save(oldLease)
            assertNull(AtomicRunLeaseStore(context, legacy, name).load())
        } finally {
            context.deleteSharedPreferences(name)
            File(context.noBackupFilesDir, name).delete()
        }
    }
}
