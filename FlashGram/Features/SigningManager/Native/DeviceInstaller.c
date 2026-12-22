#include "idevice.h"
#include <arpa/inet.h>
#include <dns_sd.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { GGPairingInvalid = 1, GGConnectionUnavailable, GGUploadFailed, GGInstallFailed, GGCancelled, GGSignatureRejected };
typedef int (*GGIsCancelled)(void *);

static int ggFailed(struct IdeviceFfiError *error) {
    if (!error) return 0;
    idevice_error_free(error);
    return 1;
}

struct GGDiscovery {
    uint16_t ports[8];
    size_t count;
    DNSServiceRef resolvers[8];
    size_t resolverCount;
};

static void ggResolved(DNSServiceRef service, DNSServiceFlags flags, uint32_t interface, DNSServiceErrorType error,
                       const char *fullName, const char *host, uint16_t port, uint16_t txtLength,
                       const unsigned char *txt, void *context) {
    struct GGDiscovery *results = context;
    if (error || results->count == 8 || port == 0) return;
    port = ntohs(port);
    for (size_t index = 0; index < results->count; index++) {
        if (results->ports[index] == port) return;
    }
    results->ports[results->count++] = port;
}

static void ggFound(DNSServiceRef service, DNSServiceFlags flags, uint32_t interface, DNSServiceErrorType error,
                    const char *name, const char *type, const char *domain, void *context) {
    struct GGDiscovery *results = context;
    if (error || !(flags & kDNSServiceFlagsAdd) || results->resolverCount == 8) return;
    DNSServiceRef resolver = NULL;
    if (DNSServiceResolve(&resolver, 0, interface, name, type, domain, ggResolved, context) == kDNSServiceErr_NoError) {
        results->resolvers[results->resolverCount++] = resolver;
    }
}

static void ggDiscoverPorts(struct GGDiscovery *results) {
    DNSServiceRef browser = NULL;
    if (DNSServiceBrowse(&browser, 0, 0, "_remotepairing._tcp", "local.", ggFound, results)) return;
    for (int attempt = 0; attempt < 12; attempt++) {
        DNSServiceRef refs[9] = { browser };
        struct pollfd connections[9] = {0};
        size_t count = results->resolverCount + 1;
        for (size_t index = 1; index < count; index++) refs[index] = results->resolvers[index - 1];
        for (size_t index = 0; index < count; index++) {
            connections[index].fd = DNSServiceRefSockFD(refs[index]);
            connections[index].events = POLLIN;
        }
        if (poll(connections, (nfds_t)count, 200) > 0) {
            for (size_t index = 0; index < count; index++) {
                if (connections[index].revents & POLLIN) DNSServiceProcessResult(refs[index]);
            }
        }
    }
    for (size_t index = 0; index < results->resolverCount; index++) DNSServiceRefDeallocate(results->resolvers[index]);
    DNSServiceRefDeallocate(browser);
}

static int ggPortReachable(const struct sockaddr_in *address) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 0;
    int connected = 0;
    if (fcntl(fd, F_SETFL, O_NONBLOCK) == 0) {
        if (connect(fd, (const struct sockaddr *)address, sizeof(*address)) == 0) {
            connected = 1;
        } else if (errno == EINPROGRESS) {
            struct pollfd socketState = { .fd = fd, .events = POLLOUT };
            int socketError = 0;
            socklen_t length = sizeof(socketError);
            connected = poll(&socketState, 1, 800) > 0 &&
                        getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 && socketError == 0;
        }
    }
    close(fd);
    return connected;
}

static int ggConnect(struct RpPairingFileHandle *pairing, struct AdapterHandle **adapter,
                     struct RsdHandshakeHandle **handshake, GGIsCancelled cancel, void *context) {
    struct GGDiscovery discovery = { .ports = {49152}, .count = 1 };
    ggDiscoverPorts(&discovery);
    for (size_t index = 0; index < discovery.count; index++) {
        if (cancel(context)) return GGCancelled;
        struct sockaddr_in address = {
            .sin_len = sizeof(address), .sin_family = AF_INET, .sin_port = htons(discovery.ports[index])
        };
        inet_pton(AF_INET, "10.7.0.1", &address.sin_addr);
        if (!ggPortReachable(&address)) continue;
        if (!ggFailed(tunnel_create_rppairing((const idevice_sockaddr *)&address, sizeof(address), "FlashGram",
                                             pairing, NULL, NULL, adapter, handshake))) return 0;
    }
    return GGConnectionUnavailable;
}

int gg_device_validate_pairing(const uint8_t *data, size_t length) {
    struct RpPairingFileHandle *pairing = NULL;
    int failed = ggFailed(rp_pairing_file_from_bytes(data, length, &pairing));
    if (pairing) rp_pairing_file_free(pairing);
    return !failed;
}

/* RPPairing files created by idevice_pair can contain keys without a UDID.
 * Obtain the actual device identifier over the authenticated local tunnel. */
int gg_device_resolve_udid(const uint8_t *data, size_t length, GGIsCancelled cancel,
                           void *context, char *outUDID, size_t capacity) {
    struct RpPairingFileHandle *pairing = NULL;
    struct AdapterHandle *adapter = NULL;
    struct RsdHandshakeHandle *handshake = NULL;
    struct LockdowndClientHandle *lockdown = NULL;
    plist_t value = NULL;
    int result = GGPairingInvalid;
    if (!outUDID || capacity < 65) return result;
    outUDID[0] = '\0';
    if (ggFailed(rp_pairing_file_from_bytes(data, length, &pairing))) goto cleanup;
    result = ggConnect(pairing, &adapter, &handshake, cancel, context);
    if (result) goto cleanup;
    result = GGConnectionUnavailable;
    if (cancel(context)) { result = GGCancelled; goto cleanup; }
    if (ggFailed(lockdownd_connect_rsd(adapter, handshake, &lockdown))) goto cleanup;
    if (ggFailed(lockdownd_get_value(lockdown, "UniqueDeviceID", NULL, &value)) || !value) goto cleanup;
    uint64_t size = 0;
    const char *udid = plist_get_string_ptr(value, &size);
    if (!udid || size < 20 || size > 64 || size >= capacity) goto cleanup;
    for (uint64_t index = 0; index < size; index++) {
        const char c = udid[index];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
              (c >= 'A' && c <= 'F') || c == '-')) goto cleanup;
    }
    memcpy(outUDID, udid, (size_t)size);
    outUDID[size] = '\0';
    result = 0;
cleanup:
    if (value) plist_free(value);
    if (lockdown) lockdownd_client_free(lockdown);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    if (pairing) rp_pairing_file_free(pairing);
    return result;
}

int gg_device_install_ipa(const uint8_t *data, size_t length, const char *localPath, const char *job,
                          GGIsCancelled cancel, void *context) {
    struct RpPairingFileHandle *pairing = NULL;
    struct AdapterHandle *adapter = NULL;
    struct RsdHandshakeHandle *handshake = NULL;
    struct AfcClientHandle *afc = NULL;
    struct AfcFileHandle *remoteFile = NULL;
    struct InstallationProxyClientHandle *installer = NULL;
    int result = GGPairingInvalid;
    char remotePath[144];
    snprintf(remotePath, sizeof(remotePath), "/PublicStaging/%s.ipa", job);
    int uploaded = 0;
    FILE *localFile = NULL;
    uint8_t *buffer = NULL;
    const size_t blockSize = 256 * 1024;

    if (ggFailed(rp_pairing_file_from_bytes(data, length, &pairing))) goto cleanup;
    result = ggConnect(pairing, &adapter, &handshake, cancel, context);
    if (result) goto cleanup;

    result = GGUploadFailed;
    if (ggFailed(afc_client_connect_rsd(adapter, handshake, &afc))) goto cleanup;
    ggFailed(afc_make_directory(afc, "/PublicStaging"));
    localFile = fopen(localPath, "rb");
    buffer = malloc(blockSize);
    if (!localFile || !buffer || ggFailed(afc_file_open(afc, remotePath, AfcWr, &remoteFile))) goto cleanup;
    uploaded = 1;

    for (;;) {
        if (cancel(context)) {
            result = GGCancelled;
            goto cleanup;
        }
        size_t length = fread(buffer, 1, blockSize, localFile);
        if (length == 0) break;
        if (ggFailed(afc_file_write(remoteFile, buffer, length))) goto cleanup;
    }
    if (ferror(localFile)) goto cleanup;
    int closeFailed = ggFailed(afc_file_close(remoteFile));
    remoteFile = NULL;
    if (closeFailed) goto cleanup;
    if (cancel(context)) {
        result = GGCancelled;
        goto cleanup;
    }

    result = GGConnectionUnavailable;
    if (ggFailed(installation_proxy_connect_rsd(adapter, handshake, &installer))) goto cleanup;
    result = GGInstallFailed;
    struct IdeviceFfiError *installError = installation_proxy_install(installer, remotePath, NULL);
    if (installError) {
        const char *message = installError->message;
        if (message && (strcasestr(message, "provisioning profile") || strcasestr(message, "code signature") ||
                        strcasestr(message, "applicationverificationfailed") || strcasestr(message, "0xe8008015") ||
                        strcasestr(message, "0xe8008018"))) {
            result = GGSignatureRejected;
        }
        idevice_error_free(installError);
        goto cleanup;
    }
    result = 0;

cleanup:
    if (installer) installation_proxy_client_free(installer);
    if (remoteFile) ggFailed(afc_file_close(remoteFile));
    if (uploaded) ggFailed(afc_remove_path(afc, remotePath));
    if (afc) afc_client_free(afc);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    if (pairing) rp_pairing_file_free(pairing);
    if (localFile) fclose(localFile);
    free(buffer);
    return result;
}

/* Query the paired device, rather than assuming a locally signed IPA is installed. */
int gg_device_is_installed(const uint8_t *data, size_t length, const char *bundleID,
                           GGIsCancelled cancel, void *context, int *installed) {
    struct RpPairingFileHandle *pairing = NULL;
    struct AdapterHandle *adapter = NULL;
    struct RsdHandshakeHandle *handshake = NULL;
    struct InstallationProxyClientHandle *installer = NULL;
    void *apps = NULL;
    size_t count = 0;
    int result = GGPairingInvalid;
    *installed = 0;
    if (ggFailed(rp_pairing_file_from_bytes(data, length, &pairing))) goto cleanup;
    result = ggConnect(pairing, &adapter, &handshake, cancel, context);
    if (result) goto cleanup;
    result = GGConnectionUnavailable;
    if (ggFailed(installation_proxy_connect_rsd(adapter, handshake, &installer))) goto cleanup;
    if (cancel(context)) { result = GGCancelled; goto cleanup; }
    const char *ids[] = { bundleID };
    if (ggFailed(installation_proxy_get_apps(installer, "User", ids, 1, &apps, &count))) goto cleanup;
    if (cancel(context)) { result = GGCancelled; goto cleanup; }
    /* Lookup is limited to the requested identifier. Verify the returned identity. */
    for (size_t index = 0; index < count; index++) {
        plist_t entry = ((plist_t *)apps)[index];
        plist_t field = plist_dict_get_item(entry, "CFBundleIdentifier");
        uint64_t size = 0;
        const char *identifier = field ? plist_get_string_ptr(field, &size) : NULL;
        if (identifier && size == strlen(bundleID) && memcmp(identifier, bundleID, size) == 0) {
            *installed = 1;
            break;
        }
    }
    /* A response without the requested identity is inconclusive if it contained an entry. */
    if (count != 0 && !*installed) goto cleanup;
    result = 0;
cleanup:
    if (apps) idevice_plist_array_free((plist_t *)apps, count);
    if (installer) installation_proxy_client_free(installer);
    if (handshake) rsd_handshake_free(handshake);
    if (adapter) adapter_free(adapter);
    if (pairing) rp_pairing_file_free(pairing);
    return result;
}
