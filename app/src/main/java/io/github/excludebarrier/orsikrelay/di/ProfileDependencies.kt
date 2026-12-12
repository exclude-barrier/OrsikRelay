package io.github.excludebarrier.orsikrelay.di

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import io.github.excludebarrier.orsikrelay.data.chat.SharedPreferencesChatDraftRepository
import io.github.excludebarrier.orsikrelay.data.chat.SharedPreferencesChatDraftStore
import io.github.excludebarrier.orsikrelay.data.chat.SharedPreferencesModelMemory
import io.github.excludebarrier.orsikrelay.data.connection.EndpointResolver
import io.github.excludebarrier.orsikrelay.data.connection.ServerConnectionAdmin
import io.github.excludebarrier.orsikrelay.data.connection.StoredProfileConnectionCheck
import io.github.excludebarrier.orsikrelay.data.device.CredentialStoreDeviceCredentialSaver
import io.github.excludebarrier.orsikrelay.data.device.SharedPreferencesDeviceCredentialMetadataStore
import io.github.excludebarrier.orsikrelay.data.profile.ActiveServerSelectionStore
import io.github.excludebarrier.orsikrelay.data.profile.ProfileDraftClearer
import io.github.excludebarrier.orsikrelay.data.profile.RunApprovalCapabilityStore
import io.github.excludebarrier.orsikrelay.data.profile.ServerProfileAdmin
import io.github.excludebarrier.orsikrelay.data.profile.ServerProfileRepository
import io.github.excludebarrier.orsikrelay.data.profile.SharedPreferencesActiveServerSelectionStore
import io.github.excludebarrier.orsikrelay.data.profile.SharedPreferencesRunApprovalCapabilityStore
import io.github.excludebarrier.orsikrelay.data.profile.SharedPreferencesServerProfileMetadataStore
import io.github.excludebarrier.orsikrelay.data.session.StartupProfile
import io.github.excludebarrier.orsikrelay.data.session.resolveStartupProfile
import io.github.excludebarrier.orsikrelay.domain.connection.ProfileConnectionCoordinator
import io.github.excludebarrier.orsikrelay.domain.device.DeviceDisconnectCoordinator
import io.github.excludebarrier.orsikrelay.domain.device.DevicePairingCoordinator
import io.github.excludebarrier.orsikrelay.network.HermesConnectionClient
import io.github.excludebarrier.orsikrelay.network.HermesDevicePairClient
import io.github.excludebarrier.orsikrelay.network.HermesDeviceSelfRevokeClient
import io.github.excludebarrier.orsikrelay.network.HermesHttp
import io.github.excludebarrier.orsikrelay.network.HermesServerIdentityClient
import io.github.excludebarrier.orsikrelay.security.clientcert.KeyChainIdentitySource
import io.github.excludebarrier.orsikrelay.security.credential.AndroidKeystoreCredentialStore

/** Stores, pairing and route selection shared by every feature in the app graph. */
internal class ProfileDependencies(
    applicationContext: Context,
    selectionStore: ActiveServerSelectionStore?,
    capabilityStore: RunApprovalCapabilityStore?,
) {
    val credentialStore = AndroidKeystoreCredentialStore(applicationContext)
    private val metadataStore = SharedPreferencesServerProfileMetadataStore(applicationContext)
    val selection = selectionStore ?: SharedPreferencesActiveServerSelectionStore(applicationContext)
    val capabilities = capabilityStore ?: SharedPreferencesRunApprovalCapabilityStore(applicationContext)
    val modelMemory = SharedPreferencesModelMemory(applicationContext)
    val drafts = SharedPreferencesChatDraftRepository(
        store = SharedPreferencesChatDraftStore(applicationContext)
    )

    private val deviceMetadata = SharedPreferencesDeviceCredentialMetadataStore(applicationContext)
    private val deviceSaver = CredentialStoreDeviceCredentialSaver(
        credentialStore = credentialStore,
        metadataStore = deviceMetadata
    )
    private val revokeDevice = HermesDeviceSelfRevokeClient()
    private lateinit var endpointResolver: EndpointResolver

    val repository = ServerProfileRepository(
        metadataStore = metadataStore,
        credentialStore = credentialStore,
        profileDraftClearer = ProfileDraftClearer { profileId ->
            drafts.clearProfile(profileId)
            modelMemory.forget(profileId)
        },
        selectionStore = selection,
        deviceCredentialSaver = deviceSaver,
        deviceCredentialMetadataStore = deviceMetadata,
        runApprovalCapabilityStore = capabilities,
        endpoints = { endpointResolver }
    )

    init {
        endpointResolver = EndpointResolver(
            probe = HermesServerIdentityClient()::probe,
            pin = { profileId, serverId ->
                repository.get(profileId)?.let { profile ->
                    repository.updateConnection(profileId, profile.connection.withServerId(serverId))
                }
            },
            bindClientCertificate = HermesHttp.clientCertificates::bind
        )
        HermesHttp.identitySource = KeyChainIdentitySource(applicationContext)
        applicationContext.getSystemService(ConnectivityManager::class.java)
            ?.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = endpointResolver.invalidate()
                override fun onLost(network: Network) = endpointResolver.invalidate()
            })
    }

    val admin = ServerProfileAdmin(repository)
    val connectionAdmin = ServerConnectionAdmin(repository, endpointResolver)
    val coordinator = ProfileConnectionCoordinator(
        connectionProbe = HermesConnectionClient(),
        profileSaver = repository
    )
    val pairing = DevicePairingCoordinator(
        pairTransport = HermesDevicePairClient(),
        connectionProbe = HermesConnectionClient(),
        pairedProfileSaver = repository,
        selfRevokeTransport = revokeDevice
    )
    val disconnect = DeviceDisconnectCoordinator(
        disconnectSource = admin,
        selfRevokeTransport = revokeDevice,
        profileAdmin = admin
    )
    val connectionCheck = StoredProfileConnectionCheck(
        profileRepository = repository,
        credentialStore = credentialStore,
        probe = HermesConnectionClient()
    )

    fun startupProfile(): StartupProfile = resolveStartupProfile(
        metadataStore = metadataStore,
        credentialStore = credentialStore,
        selectionStore = selection
    )
}
