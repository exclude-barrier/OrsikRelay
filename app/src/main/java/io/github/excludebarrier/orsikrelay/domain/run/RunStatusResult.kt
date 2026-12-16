package io.github.excludebarrier.orsikrelay.domain.run

/** Closed set of run-status read failure reasons. */
sealed interface RunStatusError {
    /** A locally invalid input (URL, credential or run ID) was rejected. */
    data object InvalidInput : RunStatusError

    /** The server rejected the bearer key (HTTP 401/403). */
    data object InvalidCredentials : RunStatusError

    /** The server answered 404: the run is unknown, foreign or expired. */
    data object NotFound : RunStatusError

    /** The server answered 409. No automatic retry is performed. */
    data object Conflict : RunStatusError

    /** The server answered 429. No automatic retry is performed. */
    data object RateLimited : RunStatusError

    /** The TLS handshake or certificate validation failed. */
    data object Tls : RunStatusError

    /** The request timed out. */
    data object Timeout : RunStatusError

    /** The network is unreachable or the connection failed. */
    data object Network : RunStatusError

    /** Any other unexpected HTTP status (including redirects). */
    data object Http : RunStatusError

    /** The response is not the expected `GET /v1/runs/{id}` contract. */
    data object IncompatibleApi : RunStatusError
}

/**
 * Closed result of one run-status read. Every failure maps to a
 * closed [RunStatusError]; no response body, URL, run ID or exception
 * text ever escapes into the result.
 */
sealed interface RunStatusResult {
    /** The server returned the pollable status of exactly the requested run. */
    data class Known(
        val status: RunServerStatus,
        /** Set only for [RunServerStatus.UNKNOWN] with a valid acknowledgement key. */
        val lostRun: LostRun? = null
    ) : RunStatusResult

    /** The status read failed; [error] is closed and generic. */
    data class Failure(val error: RunStatusError) : RunStatusResult
}

/**
 * What the core needs to close a lost run: the admission it belongs to and
 * the execution generation it was started in (both from the status read).
 */
data class LostRun(val admissionId: String, val generation: Int)
