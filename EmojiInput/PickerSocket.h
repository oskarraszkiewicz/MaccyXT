#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/message.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static NSString *const PickerHostBundleID = @"xyz.raszkiewicz.MaccyExtended";
static const NSUInteger PickerMessageLimit = 4096;
static const NSUInteger PickerTextLimit = 1024;
static const uint64_t PickerIOTimeout = NSEC_PER_SEC;

static uint64_t pickerTime(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static BOOL pickerWait(int fd, short events, uint64_t deadline) {
    struct pollfd descriptor = { .fd = fd, .events = events };
    for (;;) {
        uint64_t now = pickerTime();
        if (now >= deadline) return NO;
        int milliseconds = (int)((deadline - now + NSEC_PER_MSEC - 1) / NSEC_PER_MSEC);
        int result = poll(&descriptor, 1, milliseconds);
        if (result > 0) return YES;
        if (result == 0 || errno != EINTR) return NO;
    }
}

// Returns a nonblocking, close-on-exec socket or -1 on failure.
static int pickerConnect(pid_t hostPID, uint64_t deadline) {
    NSString *name = [NSString stringWithFormat:@"maccyxt-imk-v1-%d.sock", hostPID];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    const char *pathBytes = path.fileSystemRepresentation;
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    if (!pathBytes || strlen(pathBytes) >= sizeof(address.sun_path)) return -1;
    strlcpy(address.sun_path, pathBytes, sizeof(address.sun_path));
    socklen_t addressLength = (socklen_t)SUN_LEN(&address);
    address.sun_len = (unsigned char)addressLength;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    int enabled = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled)) < 0) {
        close(fd);
        return -1;
    }
    if (connect(fd, (const struct sockaddr *)&address, addressLength) == 0) return fd;
    int reason = errno;
    if ((reason == EINPROGRESS || reason == EINTR) && pickerWait(fd, POLLOUT, deadline)) {
        socklen_t length = sizeof(reason);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &reason, &length) == 0 && reason == 0) return fd;
    }
    close(fd);
    return -1;
}

static SecRequirementRef pickerHostRequirement(void) {
    static SecRequirementRef requirement;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *condition = [NSString stringWithFormat:
            @"anchor apple generic and identifier \"%@\" and certificate leaf[subject.OU] = \"JRKN97YM52\"",
            PickerHostBundleID];
        SecRequirementRef compiled = NULL;
        if (SecRequirementCreateWithString((__bridge CFStringRef)condition, kSecCSDefaultFlags,
                                           &compiled) == errSecSuccess) {
            requirement = compiled;
        } else if (compiled) {
            CFRelease(compiled);
        }
    });
    return requirement;
}

static BOOL pickerAuthenticateHost(int fd, pid_t expectedPID) {
    uid_t uid;
    gid_t gid;
    pid_t pid;
    socklen_t length = sizeof(pid);
    if (getpeereid(fd, &uid, &gid) != 0 || uid != geteuid() ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) != 0 ||
        length != sizeof(pid) || pid != expectedPID) return NO;

    // Bind validation to the socket's audit identity, rather than looking
    // up only its PID, which could be reused after the peer exits.
    audit_token_t token;
    length = sizeof(token);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) != 0 ||
        length != sizeof(token)) return NO;
    // Reuse only the static rule, never the result for a process or socket.
    SecRequirementRef requirement = pickerHostRequirement();
    if (!requirement) return NO;
    NSData *audit = [NSData dataWithBytes:&token length:sizeof(token)];
    NSDictionary *attributes = @{ (__bridge NSString *)kSecGuestAttributeAudit: audit };
    SecCodeRef code = NULL;
    if (SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attributes,
                                      kSecCSDefaultFlags, &code) != errSecSuccess) return NO;
    BOOL valid = SecCodeCheckValidity(code, kSecCSDefaultFlags, requirement) == errSecSuccess;
    CFRelease(code);
    return valid;
}

static NSData *pickerReadMessage(int fd, uint64_t deadline) {
    NSMutableData *data = [NSMutableData data];
    uint8_t bytes[1024];
    while (pickerTime() < deadline) {
        ssize_t count = recv(fd, bytes, sizeof(bytes), 0);
        if (count == 0) return data;
        if (count > 0) {
            if (data.length + (NSUInteger)count > PickerMessageLimit) return nil;
            [data appendBytes:bytes length:(NSUInteger)count];
            continue;
        }
        if (errno == EINTR) continue;
        if (errno != EAGAIN && errno != EWOULDBLOCK) break;
        if (!pickerWait(fd, POLLIN, deadline)) break;
    }
    return nil;
}

static NSDictionary *pickerDecode(NSData *data) {
    // Foundation also accepts UTF-16/32 JSON. A literal zero byte is never
    // valid in JSON text (escaped U+0000 remains valid in a field).
    if (data.length == 0 || data.length > PickerMessageLimit || memchr(data.bytes, 0, data.length) ||
        ![[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![json isKindOfClass:NSDictionary.class] || [json count] != 3) return nil;
    NSNumber *pid = json[@"pid"];
    NSString *bundleID = json[@"bundleID"];
    NSString *text = json[@"text"];
    if (![pid isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)pid) != CFNumberGetTypeID() ||
        CFNumberIsFloatType((__bridge CFNumberRef)pid) ||
        pid.longLongValue <= 0 || pid.longLongValue > INT32_MAX ||
        ![bundleID isKindOfClass:NSString.class] || bundleID.length == 0 ||
        ![text isKindOfClass:NSString.class]) return nil;
    NSUInteger textBytes = [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (textBytes == 0 || textBytes > PickerTextLimit) return nil;
    return json;
}

static void pickerRespondAndClose(int fd, BOOL dispatched) {
    // Nonblocking one-byte acknowledgement, never retry insertion or rely
    // on acknowledgement delivery for its outcome.
    char response = dispatched ? '1' : '0';
    (void)send(fd, &response, sizeof(response), 0);
    close(fd);
}
