package io.github.excludebarrier.orsikrelay.domain.run

/** Closed status vocabulary for Mobile v1 run responses. */
enum class RunServerStatus(val wireValue: String, val isTerminal: Boolean = false) {
    QUEUED("queued"),
    RUNNING("running"),
    WAITING_FOR_APPROVAL("waiting_for_approval"),
    STOPPING("stopping"),
    COMPLETED("completed", isTerminal = true),
    FAILED("failed", isTerminal = true),
    CANCELLED("cancelled", isTerminal = true),
    INTERRUPTED("interrupted", isTerminal = true),

    /** The server lost the run. Resolve it explicitly before releasing its ownership. */
    UNKNOWN("unknown");

    val acknowledgesStop: Boolean
        get() = this == STOPPING || isTerminal

    companion object {
        fun fromWire(value: String): RunServerStatus? = entries.firstOrNull { it.wireValue == value }
    }
}
