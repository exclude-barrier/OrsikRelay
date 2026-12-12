package io.github.excludebarrier.orsikrelay.di

import android.content.Context
import androidx.annotation.VisibleForTesting
import io.github.excludebarrier.orsikrelay.data.chat.ChatAttachmentSource
import io.github.excludebarrier.orsikrelay.data.chat.ChatDraftRepository
import io.github.excludebarrier.orsikrelay.data.chat.SharedPreferencesChatDraftRepository
import io.github.excludebarrier.orsikrelay.data.chat.SlashCommandRepository
import io.github.excludebarrier.orsikrelay.data.files.FilesRepository
import io.github.excludebarrier.orsikrelay.data.host.HostMetricsRepository
import io.github.excludebarrier.orsikrelay.data.message.MessageHistoryRepository
import io.github.excludebarrier.orsikrelay.data.notification.NotificationPermissionStore
import io.github.excludebarrier.orsikrelay.data.profile.ActiveServerSelectionStore
import io.github.excludebarrier.orsikrelay.data.profile.RunApprovalCapabilityStore
import io.github.excludebarrier.orsikrelay.data.session.SessionCreateRepository
import io.github.excludebarrier.orsikrelay.data.session.SessionListRepository
import io.github.excludebarrier.orsikrelay.data.session.SessionManageRepository
import io.github.excludebarrier.orsikrelay.data.session.StartupProfile
import io.github.excludebarrier.orsikrelay.data.terminal.TerminalRepository
import io.github.excludebarrier.orsikrelay.domain.chat.ExecuteSlashCommand
import io.github.excludebarrier.orsikrelay.domain.chat.ModelMemory
import io.github.excludebarrier.orsikrelay.domain.chat.ModelOptionsSource
import io.github.excludebarrier.orsikrelay.domain.chat.SlashCommandSource
import io.github.excludebarrier.orsikrelay.domain.connection.ProfileConnectionCoordinator
import io.github.excludebarrier.orsikrelay.domain.device.DeviceDisconnectCoordinator
import io.github.excludebarrier.orsikrelay.domain.device.DevicePairingCoordinator
import io.github.excludebarrier.orsikrelay.domain.files.FilesSource
import io.github.excludebarrier.orsikrelay.domain.home.ServerConnectionCheck
import io.github.excludebarrier.orsikrelay.domain.host.HostMetricsSource
import io.github.excludebarrier.orsikrelay.domain.message.MessageHistorySource
import io.github.excludebarrier.orsikrelay.domain.notification.NotificationCoordinator
import io.github.excludebarrier.orsikrelay.domain.profile.ConnectionAdmin
import io.github.excludebarrier.orsikrelay.domain.profile.ProfileAdmin
import io.github.excludebarrier.orsikrelay.domain.run.RunApprovalRequester
import io.github.excludebarrier.orsikrelay.domain.run.RunSessionController
import io.github.excludebarrier.orsikrelay.domain.run.RunStatusRequester
import io.github.excludebarrier.orsikrelay.domain.run.RunSteerRequester
import io.github.excludebarrier.orsikrelay.domain.run.RunStopRequester
import io.github.excludebarrier.orsikrelay.domain.run.RunUnknownResolver
import io.github.excludebarrier.orsikrelay.domain.session.SessionCreator
import io.github.excludebarrier.orsikrelay.domain.session.SessionManager
import io.github.excludebarrier.orsikrelay.domain.session.SessionPageSource
import io.github.excludebarrier.orsikrelay.domain.terminal.TerminalSource
import io.github.excludebarrier.orsikrelay.platform.attachment.AndroidChatAttachmentSource

/**
 * The single production dependency graph for the whole app: exactly one
 * instance of each repository, coordinator and store, wired by hand (no DI
 * framework). Extracted from [io.github.excludebarrier.orsikrelay.navigation.HermesNavHost]
 * so the navigation host stays navigation-only.
 *
 * One [SharedPreferencesChatDraftRepository] is shared by the chat screen and
 * the profile repository: profile deletion clears drafts
 * through this same instance, so no second, independent store exists.
 * The device metadata store holds ONLY non-secret metadata; the device key is
 * stored by the saver through the same Keystore-wrapped credential store as
 * the API key.
 */
internal data class AppDependencies(
    val profileAdmin: ProfileAdmin,
    val coordinator: ProfileConnectionCoordinator,
    // The pairing onboarding path and the "Gerät trennen"
    // disconnect path of the server management screen.
    val pairingCoordinator: DevicePairingCoordinator,
    val deviceDisconnectCoordinator: DeviceDisconnectCoordinator,
    val sessionPageSource: SessionPageSource,
    val sessionCreator: SessionCreator,
    val sessionManager: SessionManager,
    val slashCommands: SlashCommandSource,
    val slashExecutor: ExecuteSlashCommand,
    val slashModels: ModelOptionsSource,
    /** Last locked and recent models per server (ids only), for `/model`. */
    val modelMemory: ModelMemory,
    /** Live host values for the Home card (`GET /v1/host/metrics`). */
    val hostMetricsSource: HostMetricsSource,
    /** The bridge's server shell (`GET /v1/terminal`), when the operator enabled it. */
    val terminalSource: TerminalSource,
    /** The bridge's read-only files and projects, when the operator enabled them. */
    val filesSource: FilesSource,
    val messageHistorySource: MessageHistorySource,
    val runController: RunSessionController,
    val runStopRequester: RunStopRequester,
    val runSteerRequester: RunSteerRequester,
    val runApprovalRequester: RunApprovalRequester,
    /** Reads `GET /v1/runs/{run_id}` for the manual uncertain-run recovery. */
    val runStatusRequester: RunStatusRequester,
    /** Closes a run the core lost (`POST /v1/runs/{id}/resolve-unknown`). */
    val runUnknownResolver: RunUnknownResolver,
    val serverConnectionCheck: ServerConnectionCheck,
    val notificationCoordinator: NotificationCoordinator,
    val notificationPermissionStore: NotificationPermissionStore,
    val capabilityStore: RunApprovalCapabilityStore,
    val chatDraftRepository: ChatDraftRepository,
    /** Reads a picked attachment's metadata/bytes through the ContentResolver. */
    val chatAttachmentSource: ChatAttachmentSource,
    val selectionStore: ActiveServerSelectionStore,
    /** A profile's private and public endpoint (mode, mTLS alias, route). */
    val connectionAdmin: ConnectionAdmin,
    val startupResolver: () -> StartupProfile,
)

/**
 * Process-scoped holder of the single production [AppDependencies] graph.
 *
 * The graph owns the app-level live-run state and its stream (through
 * [RunSessionController]): a chat screen that is re-created by a
 * configuration change must be able to re-attach to the still-running turn.
 * A composition-scoped `remember { lazy { … } }` built a NEW graph - and
 * therefore an empty `activeRun` - on every Activity recreation, so the
 * re-created screen lost the live-turn binding while the previous graph kept
 * the stream and the foreground service alive.
 *
 * Scope of this holder is deliberately the LIVE PROCESS only: it survives an
 * Activity or view-model recreation inside the same process and dies with the
 * process. The graph itself is not persisted; process-death recovery of a
 * confirmed run is limited to the run lease the controller writes.
 *
 * Injected test stores always bypass the cache: a caller that supplies its own
 * [selectionStore]/[capabilityStore] gets a fresh, isolated graph, exactly as
 * before.
 */
internal object AppDependenciesHolder {
    @Volatile
    private var cached: AppDependencies? = null

    fun get(
        applicationContext: Context,
        selectionStore: ActiveServerSelectionStore? = null,
        capabilityStore: RunApprovalCapabilityStore? = null,
    ): AppDependencies {
        if (selectionStore != null || capabilityStore != null) {
            return buildAppDependencies(applicationContext, selectionStore, capabilityStore)
        }
        val existing = cached
        if (existing != null) return existing
        return synchronized(this) {
            cached ?: buildAppDependencies(applicationContext, selectionStore, capabilityStore)
                .also { cached = it }
        }
    }

    /**
     * Drops the process-scoped cached graph. Test-only: without this a
     * cached production graph (including a live [io.github.excludebarrier.orsikrelay.domain.run.RunSessionController]
     * and its coroutine scope) would leak into later tests in the same process.
     */
    @VisibleForTesting
    internal fun resetForTest() {
        synchronized(this) { cached = null }
    }
}

/**
 * Builds the production [AppDependencies] graph for [applicationContext].
 * [selectionStore] and [capabilityStore] may be injected (tests); when null
 * the app-private SharedPreferences-backed stores are created.
 */
internal fun buildAppDependencies(
    applicationContext: Context,
    selectionStore: ActiveServerSelectionStore? = null,
    capabilityStore: RunApprovalCapabilityStore? = null,
): AppDependencies {
    val profiles = ProfileDependencies(applicationContext, selectionStore, capabilityStore)
    val runs = RunDependencies(applicationContext, profiles)
    val profileRepository = profiles.repository
    val credentialStore = profiles.credentialStore
    val slashRepository = SlashCommandRepository(profileRepository, credentialStore)
    return AppDependencies(
        profileAdmin = profiles.admin,
        connectionAdmin = profiles.connectionAdmin,
        coordinator = profiles.coordinator,
        pairingCoordinator = profiles.pairing,
        deviceDisconnectCoordinator = profiles.disconnect,
        sessionPageSource = SessionListRepository(profileRepository, credentialStore),
        sessionCreator = SessionCreateRepository(profileRepository, credentialStore),
        sessionManager = SessionManageRepository(profileRepository, credentialStore),
        slashCommands = slashRepository,
        slashExecutor = ExecuteSlashCommand(slashRepository),
        slashModels = slashRepository,
        modelMemory = profiles.modelMemory,
        hostMetricsSource = HostMetricsRepository(profileRepository, credentialStore),
        terminalSource = TerminalRepository(profileRepository, credentialStore),
        filesSource = FilesRepository(profileRepository, credentialStore),
        messageHistorySource = MessageHistoryRepository(profileRepository, credentialStore),
        runController = runs.controller,
        runStopRequester = runs.stop,
        runSteerRequester = runs.steer,
        runApprovalRequester = runs.approval,
        runStatusRequester = runs.status,
        runUnknownResolver = runs.resolveUnknown,
        serverConnectionCheck = profiles.connectionCheck,
        notificationCoordinator = runs.notifications,
        notificationPermissionStore = runs.notificationPermissions,
        chatDraftRepository = profiles.drafts,
        chatAttachmentSource = AndroidChatAttachmentSource(applicationContext),
        selectionStore = profiles.selection,
        capabilityStore = profiles.capabilities,
        startupResolver = profiles::startupProfile
    )
}
