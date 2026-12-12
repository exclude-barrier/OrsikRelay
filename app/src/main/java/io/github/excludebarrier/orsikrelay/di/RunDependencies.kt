package io.github.excludebarrier.orsikrelay.di

import android.content.Context
import io.github.excludebarrier.orsikrelay.R
import io.github.excludebarrier.orsikrelay.data.message.StreamingChatRepository
import io.github.excludebarrier.orsikrelay.data.notification.SharedPreferencesNotificationPermissionStore
import io.github.excludebarrier.orsikrelay.data.run.RunApprovalCapabilityRepository
import io.github.excludebarrier.orsikrelay.data.run.RunApprovalRepository
import io.github.excludebarrier.orsikrelay.data.run.RunStatusRepository
import io.github.excludebarrier.orsikrelay.data.run.RunSteerRepository
import io.github.excludebarrier.orsikrelay.data.run.RunStopRepository
import io.github.excludebarrier.orsikrelay.data.run.RunUnknownResolveRepository
import io.github.excludebarrier.orsikrelay.data.run.AtomicRunLeaseStore
import io.github.excludebarrier.orsikrelay.domain.notification.NotificationCoordinator
import io.github.excludebarrier.orsikrelay.domain.run.RunSessionController
import io.github.excludebarrier.orsikrelay.network.HermesRunApprovalClient
import io.github.excludebarrier.orsikrelay.network.HermesRunStatusClient
import io.github.excludebarrier.orsikrelay.network.HermesRunSteerClient
import io.github.excludebarrier.orsikrelay.network.HermesRunStopClient
import io.github.excludebarrier.orsikrelay.platform.notification.AndroidNotificationManager
import io.github.excludebarrier.orsikrelay.platform.notification.AppForegroundTracker
import io.github.excludebarrier.orsikrelay.platform.run.AndroidRunForegroundServiceStarter

/** The single run controller and its actions, permissions and notification side effects. */
internal class RunDependencies(
    applicationContext: Context,
    profiles: ProfileDependencies,
) {
    val notificationPermissions = SharedPreferencesNotificationPermissionStore(applicationContext)
    val notifications = NotificationCoordinator(
        poster = AndroidNotificationManager(applicationContext),
        isForeground = { AppForegroundTracker.isForeground },
        serverNameProvider = { profileId ->
            profiles.admin.listProfiles().firstOrNull { it.id == profileId }?.profileName.orEmpty()
        },
        fallbackTitle = applicationContext.getString(R.string.notification_fallback_title)
    )
    val controller = RunSessionController(
        chatSource = StreamingChatRepository(
            profileRepository = profiles.repository,
            credentialStore = profiles.credentialStore,
            runApprovalCapabilitySource = RunApprovalCapabilityRepository(profiles.capabilities)
        ),
        serviceStarter = AndroidRunForegroundServiceStarter(applicationContext),
        notificationCoordinator = notifications,
        ioDispatcher = kotlinx.coroutines.Dispatchers.IO,
        leaseStore = AtomicRunLeaseStore(applicationContext),
        isLeaseRestorable = { lease ->
            profiles.admin.listProfiles().any { it.id == lease.profileId }
        }
    )
    val stop = RunStopRepository(
        profileRepository = profiles.repository,
        credentialStore = profiles.credentialStore,
        runStopTransport = HermesRunStopClient()
    )
    val steer = RunSteerRepository(
        profileRepository = profiles.repository,
        credentialStore = profiles.credentialStore,
        runSteerTransport = HermesRunSteerClient()
    )
    val approval = RunApprovalRepository(
        profileRepository = profiles.repository,
        credentialStore = profiles.credentialStore,
        runApprovalTransport = HermesRunApprovalClient()
    )
    val status = RunStatusRepository(
        profileRepository = profiles.repository,
        credentialStore = profiles.credentialStore,
        runStatusTransport = HermesRunStatusClient()
    )
    val resolveUnknown = RunUnknownResolveRepository(
        profileRepository = profiles.repository,
        credentialStore = profiles.credentialStore
    )
}
