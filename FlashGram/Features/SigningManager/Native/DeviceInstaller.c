#include "idevice.h"
#include <arpa/inet.h>
#include <dns_sd.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <poll.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

/* The numbers are shared with GGSigningOnDeviceInstaller.swift. */
enum {
    GGPairingInvalid = 1, GGConnectionUnavailable, GGUploadFailed, GGInstallFailed, GGCancelled, GGSignatureRejected,
    GGTunnelOff, GGDeviceSilent, GGPairingRefused
};
/* IdeviceError::code() of the library for every error of the pairing itself. */
enum { GGLibraryPairingError = 103 };
typedef int (*GGIsCancelled)(void *);

static int ggFailed(struct IdeviceFfiError *error) {
    if (!error) return 0;
    idevice_error_free(error);
    return 1;
}

static uint64_t ggNow(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000;
}

/* LocalDevVPN hands packets for this address back to the iPhone itself. */
static struct sockaddr_in ggDeviceAddress(uint16_t port) {
    struct sockaddr_in address = { .sin_len = sizeof(address), .sin_family = AF_INET, .sin_port = htons(port) };
    inet_pton(AF_INET, "10.7.0.1", &address.sin_addr);
    return address;
}

enum GGTunnel { GGTunnelNone, GGTunnelOther, GGTunnelLocalDev };

/* LocalDevVPN is told by its own address. Another VPN is considered only if it leads to the device address:
 * an unrelated network may have a 10.7.0.1 of its own, which must never be mistaken for this iPhone. */
static enum GGTunnel ggTunnel(void) {
    struct sockaddr_in device = ggDeviceAddress(9), local = {0};
    socklen_t length = sizeof(local);
    /* Connecting a datagram socket sends nothing, it only chooses the route. */
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd >= 0) {
        if (connect(fd, (const struct sockaddr *)&device, sizeof(device)) ||
            getsockname(fd, (struct sockaddr *)&local, &length)) local.sin_addr.s_addr = 0;
        close(fd);
    }
    enum GGTunnel result = GGTunnelNone;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces)) return GGTunnelNone;
    for (struct ifaddrs *entry = interfaces; entry; entry = entry->ifa_next) {
        if (!entry->ifa_addr || entry->ifa_addr->sa_family != AF_INET || !(entry->ifa_flags & IFF_UP) ||
            strncmp(entry->ifa_name, "utun", 4)) continue;
        const struct in_addr address = ((const struct sockaddr_in *)(const void *)entry->ifa_addr)->sin_addr;
        if ((ntohl(address.s_addr) >> 16) == ((10 << 8) | 7)) {
            result = GGTunnelLocalDev;
            break;
        }
        if (address.s_addr == local.sin_addr.s_addr) result = GGTunnelOther;
    }
    freeifaddrs(interfaces);
    return result;
}

int gg_device_tunnel_is_up(void) {
    return ggTunnel() == GGTunnelLocalDev;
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

/* Needs Wi-Fi and the Local Network permission, so an empty answer proves nothing. */
static void ggDiscoverPorts(struct GGDiscovery *results, GGIsCancelled cancel, void *context) {
    DNSServiceRef browser = NULL;
    if (DNSServiceBrowse(&browser, 0, 0, "_remotepairing._tcp", "local.", ggFound, results)) return;
    uint64_t end = ggNow() + 2400;
    size_t known = 0;
    while (ggNow() < end && !cancel(context)) {
        DNSServiceRef refs[9] = { browser };
        struct pollfd connections[9] = {0};
        size_t count = results->resolverCount + 1;
        for (size_t index = 1; index < count; index++) refs[index] = results->resolvers[index - 1];
        for (size_t index = 0; index < count; index++) {
            connections[index].fd = DNSServiceRefSockFD(refs[index]);
            connections[index].events = POLLIN;
        }
        if (poll(connections, (nfds_t)count, 100) > 0) {
            for (size_t index = 0; index < count; index++) {
                if ((connections[index].revents & POLLIN) &&
                    DNSServiceProcessResult(refs[index]) != kDNSServiceErr_NoError) end = 0;
            }
        }
        /* Other devices of the network answer too: wait a moment longer, not the whole time. */
        if (results->count > known) {
            known = results->count;
            uint64_t soon = ggNow() + 400;
            if (soon < end) end = soon;
        }
    }
    for (size_t index = 0; index < results->resolverCount; index++) DNSServiceRefDeallocate(results->resolvers[index]);
    DNSServiceRefDeallocate(browser);
}

/* Starts a connection. Returns the socket, or -1; *connected tells whether it is ready already. */
static int ggStartConnection(uint16_t port, int *connected) {
    *connected = 0;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int enabled = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
    struct sockaddr_in address = ggDeviceAddress(port);
    if (fcntl(fd, F_SETFL, O_NONBLOCK) == 0) {
        if (connect(fd, (const struct sockaddr *)&address, sizeof(address)) == 0) {
            *connected = 1;
            return fd;
        }
        if (errno == EINPROGRESS) return fd;
    }
    close(fd);
    return -1;
}

static int ggConnected(int fd) {
    int error = 0;
    socklen_t length = sizeof(error);
    return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0;
}

/* The first message of the pairing protocol. Only the pairing service answers it in the same framing;
 * asking anything else to pair would wait forever, since the library sets no limit on that answer. */
static int ggSpeaksPairing(int fd) {
    static const char body[] =
        "{\"message\":{\"plain\":{\"_0\":{\"request\":{\"_0\":{\"handshake\":{\"_0\":{"
        "\"hostOptions\":{\"attemptPairVerify\":true},\"wireProtocolVersion\":19}}}}}}},"
        "\"originatedBy\":\"host\",\"sequenceNumber\":0}";
    static const char magic[] = "RPPairing";
    const size_t bodyLength = sizeof(body) - 1, magicLength = sizeof(magic) - 1;
    char frame[sizeof(body) + sizeof(magic) + 2];
    memcpy(frame, magic, magicLength);
    frame[magicLength] = (char)(bodyLength >> 8);
    frame[magicLength + 1] = (char)(bodyLength & 0xff);
    memcpy(frame + magicLength + 2, body, bodyLength);
    const size_t frameLength = magicLength + 2 + bodyLength;
    if (send(fd, frame, frameLength, 0) != (ssize_t)frameLength) return 0;
    char answer[sizeof(magic) - 1];
    size_t received = 0;
    const uint64_t end = ggNow() + 2500;
    while (received < sizeof(answer)) {
        const uint64_t now = ggNow();
        struct pollfd state = { .fd = fd, .events = POLLIN };
        if (now >= end || poll(&state, 1, (int)(end - now)) <= 0) return 0;
        ssize_t count = recv(fd, answer + received, sizeof(answer) - received, 0);
        if (count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR)) return 0;
        if (count > 0) received += (size_t)count;
    }
    return memcmp(answer, magic, sizeof(answer)) == 0;
}

static int ggIsPairingPort(uint16_t port) {
    int connected = 0;
    int fd = ggStartConnection(port, &connected);
    if (fd < 0) return 0;
    if (!connected) {
        struct pollfd state = { .fd = fd, .events = POLLOUT };
        connected = poll(&state, 1, 800) > 0 && ggConnected(fd);
    }
    const int result = connected && ggSpeaksPairing(fd);
    close(fd);
    return result;
}

/* The service takes any free port of this range when the iPhone starts, and without Wi-Fi nothing announces it.
 * Leaves most of the free descriptors to the rest of the application. */
static uint16_t ggFindPairingPort(GGIsCancelled cancel, void *context) {
    enum { first = 49152, last = 65535, most = 192, patience = 250 };
    struct rlimit limit = { .rlim_cur = 256 };
    getrlimit(RLIMIT_NOFILE, &limit);
    const int descriptors = limit.rlim_cur > 4096 ? 4096 : (int)limit.rlim_cur;
    size_t available = 0;
    for (int fd = 0; fd < descriptors; fd++) {
        if (fcntl(fd, F_GETFD) < 0) available++;
    }
    size_t window = available / 3;
    if (window > most) window = most;
    if (window < 8) return 0;

    struct pollfd waiting[most];
    uint16_t ports[most];
    uint64_t ends[most];
    size_t count = 0;
    uint32_t next = first;
    uint16_t found = 0;
    while (!found && (next <= last || count) && !cancel(context)) {
        while (count < window && next <= last) {
            int connected = 0;
            const uint16_t port = (uint16_t)next;
            int fd = ggStartConnection(port, &connected);
            if (fd < 0 && (errno == EMFILE || errno == ENFILE)) {
                /* Another part of the application needed them meanwhile. */
                if (!count) return 0;
                break;
            }
            next++;
            if (fd < 0) continue;
            waiting[count] = (struct pollfd){ .fd = fd, .events = POLLOUT };
            ports[count] = port;
            ends[count++] = ggNow() + patience;
        }
        if (!count) continue;
        poll(waiting, (nfds_t)count, 20);
        const uint64_t now = ggNow();
        for (size_t index = 0; index < count;) {
            const int ready = waiting[index].revents != 0;
            if (!ready && now < ends[index]) { index++; continue; }
            if (ready && !found && ggConnected(waiting[index].fd) && ggSpeaksPairing(waiting[index].fd)) found = ports[index];
            close(waiting[index].fd);
            count--;
            waiting[index] = waiting[count];
            ports[index] = ports[count];
            ends[index] = ends[count];
        }
    }
    for (size_t index = 0; index < count; index++) close(waiting[index].fd);
    return found;
}

static int ggOpenTunnel(uint16_t port, struct RpPairingFileHandle *pairing, struct AdapterHandle **adapter,
                        struct RsdHandshakeHandle **handshake) {
    struct sockaddr_in address = ggDeviceAddress(port);
    struct IdeviceFfiError *error = tunnel_create_rppairing((const idevice_sockaddr *)&address, sizeof(address), "FlashGram",
                                                            pairing, NULL, NULL, adapter, handshake);
    if (!error) return 0;
    const int result = error->code == GGLibraryPairingError ? GGPairingRefused : GGConnectionUnavailable;
    idevice_error_free(error);
    return result;
}

static int ggConnect(struct RpPairingFileHandle *pairing, struct AdapterHandle **adapter,
                     struct RsdHandshakeHandle **handshake, GGIsCancelled cancel, void *context) {
    /* The port stays the same until the iPhone restarts. */
    static _Atomic uint16_t lastPort = 0;
    const enum GGTunnel tunnel = ggTunnel();
    if (tunnel == GGTunnelNone) return GGTunnelOff;

    int result = GGDeviceSilent;
    const uint16_t remembered = atomic_load(&lastPort);
    if (remembered && ggIsPairingPort(remembered)) {
        result = ggOpenTunnel(remembered, pairing, adapter, handshake);
        if (!result) return 0;
    }
    if (cancel(context)) return GGCancelled;

    struct GGDiscovery discovery = { .ports = {49152}, .count = 1 };
    ggDiscoverPorts(&discovery, cancel, context);
    for (size_t index = 0; index < discovery.count; index++) {
        if (cancel(context)) return GGCancelled;
        const uint16_t port = discovery.ports[index];
        if (!ggIsPairingPort(port)) continue;
        result = ggOpenTunnel(port, pairing, adapter, handshake);
        if (result) continue;
        atomic_store(&lastPort, port);
        return 0;
    }
    /* The service was reached: another port would lead to the same answer. */
    if (result != GGDeviceSilent) return result;

    /* Never search through the VPN of somebody's network. */
    if (tunnel != GGTunnelLocalDev) return GGTunnelOff;
    const uint16_t port = ggFindPairingPort(cancel, context);
    if (cancel(context)) return GGCancelled;
    if (!port) return GGDeviceSilent;
    result = ggOpenTunnel(port, pairing, adapter, handshake);
    if (!result) atomic_store(&lastPort, port);
    return result;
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
