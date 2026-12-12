package io.github.excludebarrier.orsikrelay.data.run

import android.content.Context
import android.util.AtomicFile
import io.github.excludebarrier.orsikrelay.domain.run.RunLease
import io.github.excludebarrier.orsikrelay.domain.run.RunLeaseStore
import java.io.File
import java.io.FileNotFoundException
import org.json.JSONObject

/**
 * One versioned, app-private record for the confirmed run identity.
 * An empty record masks the old preferences after migration, including if
 * cleaning up the legacy copy fails. The controller calls this store on IO.
 */
internal class AtomicRunLeaseStore(
    context: Context,
    private val legacy: RunLeaseStore = SharedPreferencesRunLeaseStore(context),
    fileName: String = "orsik-run-lease.json",
) : RunLeaseStore {
    private val file = AtomicFile(File(context.noBackupFilesDir, fileName))

    override fun load(): RunLease? = synchronized(lock) {
        val bytes = try {
            file.readFully()
        } catch (error: FileNotFoundException) {
            if (file.baseFile.exists()) throw error
            return@synchronized legacy.load()?.also { lease -> save(lease) }
        }
        val record = JSONObject(bytes.decodeToString(throwOnInvalidSequence = true))
        check(record.get("version") == VERSION) { "unknown run lease version" }
        if (record.length() == 1) return@synchronized null
        RunLease(
            profileId = storedId(record, "profileId"),
            sessionId = storedId(record, "sessionId"),
            runId = storedId(record, "runId"),
        )
    }

    override fun save(lease: RunLease) = synchronized(lock) { write(lease) }

    override fun clear() = synchronized(lock) { write(null) }

    private fun write(lease: RunLease?) {
        val record = JSONObject().put("version", VERSION)
        if (lease != null) {
            record.put("profileId", lease.profileId)
            record.put("sessionId", lease.sessionId)
            record.put("runId", lease.runId)
        }
        val bytes = record.toString().encodeToByteArray()
        val stream = file.startWrite()
        try {
            stream.write(bytes)
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
        check(file.readFully().contentEquals(bytes)) { "run lease write failed" }
        // The atomic file is authoritative before deleting the legacy record.
        runCatching { legacy.clear() }
    }

    private fun storedId(record: JSONObject, field: String): String =
        (record.get(field) as? String)?.takeIf(String::isNotBlank)
            ?: error("invalid run lease IDs")

    private companion object {
        const val VERSION = 1
        val lock = Any()
    }
}
