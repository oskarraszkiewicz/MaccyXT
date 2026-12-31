#import <AppKit/AppKit.h>
#import <InputMethodKit/InputMethodKit.h>
#import "PickerSocket.h"

// One action for one controller/client. Consume before the remote call:
// an AX/paste retry would be unsafe if the outcome were ambiguous.
@interface PickerInsertion : NSObject
@property(nonatomic, strong) id<IMKTextInput> client;
@property(nonatomic) pid_t targetPID;
@property(nonatomic, copy) NSString *bundleID;
- (BOOL)matchesTargetPID:(pid_t)pid bundleID:(NSString *)bundleID;
- (BOOL)sendText:(NSString *)text toPID:(pid_t)pid bundleID:(NSString *)bundleID;
@end

@implementation PickerInsertion
- (BOOL)matchesTargetPID:(pid_t)pid bundleID:(NSString *)bundleID {
    return self.targetPID > 0 && self.targetPID == pid && [self.bundleID isEqualToString:bundleID];
}

- (BOOL)sendText:(NSString *)text toPID:(pid_t)pid bundleID:(NSString *)bundleID {
    id<IMKTextInput> client = self.client;
    self.client = nil;
    if (!client || text.length == 0 || ![self matchesTargetPID:pid bundleID:bundleID]) return NO;
    @try {
        [client insertText:text replacementRange:NSMakeRange(NSNotFound, NSNotFound)];
    } @catch (NSException *exception) {
        fprintf(stderr, "IMK insertText raised %s; no retry.\n", exception.name.UTF8String);
    }
    return YES; // Dispatch, including an ambiguous exception, does not confirm the edit.
}
@end

@interface MaccyXTEmojiInputController : IMKInputController
@property(nonatomic, strong) PickerInsertion *insertion;
@property(nonatomic) BOOL closed;
@property(nonatomic) NSUInteger activation;
- (void)cancelInsertion;
@end

static __weak MaccyXTEmojiInputController *activeController;

@implementation MaccyXTEmojiInputController
- (BOOL)client:(id<IMKTextInput>)client matchesApplication:(NSRunningApplication *)target {
    if (!client || target.processIdentifier <= 0 || target.terminated ||
        target.processIdentifier == NSProcessInfo.processInfo.processIdentifier) return NO;
    @try {
        return [target.bundleIdentifier isEqualToString:client.bundleIdentifier];
    } @catch (NSException *exception) {
        fprintf(stderr, "Cannot verify IMK client: %s\n", exception.name.UTF8String);
        return NO;
    }
}

- (BOOL)isCurrentInsertion:(PickerInsertion *)insertion {
    if (self.closed || activeController != self || !insertion || self.insertion != insertion ||
        insertion.client != self.client) return NO;
    NSRunningApplication *target = NSWorkspace.sharedWorkspace.frontmostApplication;
    return insertion.targetPID == target.processIdentifier &&
        [insertion.bundleID isEqualToString:target.bundleIdentifier] &&
        [self client:insertion.client matchesApplication:target];
}

- (void)activateServer:(id)sender {
    (void)sender;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.closed || [self isCurrentInsertion:self.insertion]) return;
        [self connectForActivation:++self.activation retries:5];
    });
}

- (void)connectForActivation:(NSUInteger)activation retries:(NSUInteger)remaining {
    if (self.closed || activation != self.activation) return;
    id<IMKTextInput> client = self.client;
    NSRunningApplication *target = NSWorkspace.sharedWorkspace.frontmostApplication;
    // IMK can activate before the recipient has attached its text client.
    if (![self client:client matchesApplication:target]) {
        if (remaining) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                [self connectForActivation:activation retries:remaining - 1];
            });
        }
        return;
    }
    if (self.closed || activation != self.activation || client != self.client) return;
    [activeController cancelInsertion];
    PickerInsertion *insertion = [PickerInsertion new];
    insertion.client = client;
    insertion.targetPID = target.processIdentifier;
    insertion.bundleID = target.bundleIdentifier;
    self.insertion = insertion;
    activeController = self;
    [self requestPickerTextForInsertion:insertion];
}

- (void)requestPickerTextForInsertion:(PickerInsertion *)insertion {
    __weak MaccyXTEmojiInputController *weakSelf = self;
    __weak PickerInsertion *weakInsertion = insertion;
    uint64_t deadline = pickerTime() + PickerIOTimeout;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSRunningApplication *> *hosts = nil;
        if (pickerTime() < deadline && weakInsertion) {
            hosts = [NSRunningApplication runningApplicationsWithBundleIdentifier:PickerHostBundleID];
        }
        int fd = -1;
        NSDictionary *message = nil;
        for (NSRunningApplication *host in hosts) {
            if (pickerTime() >= deadline || !weakInsertion) break;
            pid_t pid = host.processIdentifier;
            if (pid <= 0) continue;
            fd = pickerConnect(pid, deadline);
            if (fd < 0) continue;
            if (pickerAuthenticateHost(fd, pid)) {
                message = pickerDecode(pickerReadMessage(fd, deadline));
                break;
            }
            close(fd);
            fd = -1;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            MaccyXTEmojiInputController *controller = weakSelf;
            PickerInsertion *pending = weakInsertion;
            if (fd >= 0) {
                pid_t pid = [message[@"pid"] intValue];
                NSString *bundleID = message[@"bundleID"];
                BOOL dispatched = NO;
                // Avoid a client round trip for missing, stale or misdirected payloads.
                // Recheck the deadline after the remote client check as well.
                if (message && pickerTime() < deadline && [pending matchesTargetPID:pid bundleID:bundleID] &&
                    [controller isCurrentInsertion:pending] && pickerTime() < deadline) {
                    dispatched = [pending sendText:message[@"text"] toPID:pid bundleID:bundleID];
                }
                pickerRespondAndClose(fd, dispatched);
            }
            if (pending && controller.insertion == pending) [controller cancelInsertion];
        });
    });
}

- (void)cancelInsertion {
    self.insertion.client = nil;
    self.insertion = nil;
    if (activeController == self) activeController = nil;
}

- (void)deactivateServer:(id)sender {
    (void)sender;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.activation++;
        [self cancelInsertion];
    });
}

- (void)inputControllerWillClose {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.closed = YES;
        [self cancelInsertion];
    });
}

- (BOOL)handleEvent:(NSEvent *)event client:(id)sender {
    (void)event;
    (void)sender;
    return NO;
}
@end

static BOOL socketFrameSelfTest(NSData *payload) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return NO;
    BOOL valid = fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0 &&
        send(pair[1], payload.bytes, payload.length, 0) == (ssize_t)payload.length &&
        shutdown(pair[1], SHUT_WR) == 0 &&
        [pickerReadMessage(pair[0], pickerTime() + PickerIOTimeout) isEqualToData:payload];
    pickerRespondAndClose(pair[0], valid);
    char response = 0;
    valid = recv(pair[1], &response, sizeof(response), 0) == 1 && response == '1' && valid;
    close(pair[1]);
    if (!valid || socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return NO;
    NSData *oversized = [NSMutableData dataWithLength:PickerMessageLimit + 1];
    valid = fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0 &&
        send(pair[1], oversized.bytes, oversized.length, 0) == (ssize_t)oversized.length &&
        shutdown(pair[1], SHUT_WR) == 0 &&
        !pickerReadMessage(pair[0], pickerTime() + PickerIOTimeout);
    close(pair[0]);
    close(pair[1]);
    return valid;
}

static int selfTest(void) {
    SecRequirementRef requirement = pickerHostRequirement();
    SecCodeRef ownCode = NULL;
    if (!requirement || requirement != pickerHostRequirement() ||
        SecCodeCopySelf(kSecCSDefaultFlags, &ownCode) != errSecSuccess) return 1;
    BOOL authenticatedAsHost = SecCodeCheckValidity(ownCode, kSecCSDefaultFlags, requirement) == errSecSuccess;
    CFRelease(ownCode);
    if (authenticatedAsHost) return 1;

    NSString *fixture = @"👩🏽‍💻";
    NSTextView *view = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 220, 80)];
    view.string = @"before X after";
    view.selectedRange = NSMakeRange(7, 1);
    PickerInsertion *probe = [PickerInsertion new];
    probe.client = (id<IMKTextInput>)view;
    probe.targetPID = 42;
    probe.bundleID = @"org.example.Target";
    NSString *payload = @"{\"pid\":42,\"bundleID\":\"org.example.Target\",\"text\":\"👨🏼‍🚀é—\"}";
    NSData *encoded = [payload dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *message = pickerDecode(encoded);
    if (!socketFrameSelfTest(encoded) || !message ||
        pickerDecode([payload dataUsingEncoding:NSUTF16LittleEndianStringEncoding]) ||
        pickerDecode([payload dataUsingEncoding:NSUTF32LittleEndianStringEncoding]) ||
        pickerDecode([@"{\"pid\":true,\"bundleID\":\"org.example.Target\",\"text\":\"a\"}"
                      dataUsingEncoding:NSUTF8StringEncoding])) return 1;
    NSString *text = message[@"text"];
    if ([probe sendText:text toPID:43 bundleID:probe.bundleID] ||
        [probe sendText:text toPID:42 bundleID:probe.bundleID] ||
        ![view.string isEqualToString:@"before X after"]) return 1;
    probe.client = (id<IMKTextInput>)view;
    if ([probe sendText:text toPID:42 bundleID:@"org.example.WrongTarget"] ||
        [probe sendText:text toPID:42 bundleID:probe.bundleID] ||
        ![view.string isEqualToString:@"before X after"]) return 1;
    probe.client = (id<IMKTextInput>)view;
    if (![probe sendText:text toPID:[message[@"pid"] intValue] bundleID:message[@"bundleID"]] ||
        [probe sendText:text toPID:42 bundleID:probe.bundleID] ||
        ![view.string isEqualToString:@"before 👨🏼‍🚀é— after"]) return 1;
    view.string = @"ab";
    view.selectedRange = NSMakeRange(1, 0);
    probe.client = (id<IMKTextInput>)view;
    if (![probe sendText:fixture toPID:42 bundleID:probe.bundleID] ||
        ![view.string isEqualToString:@"a👩🏽‍💻b"]) return 1;
    puts("Picker payload: signing rule, bounded socket frame, UTF-8 JSON, graphemes, caret, selection, wrong target and no duplicate: OK");
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--self-test")) return selfTest();
        // Launch Services can supply additional arguments on a system launch.
        NSApplication *app = NSApplication.sharedApplication;
        NSBundle *bundle = NSBundle.mainBundle;
        NSString *name = [bundle objectForInfoDictionaryKey:@"InputMethodConnectionName"];
        // ARC may otherwise release the server after the nil check, before the run loop.
        __attribute__((objc_precise_lifetime)) IMKServer *server =
            [[IMKServer alloc] initWithName:name bundleIdentifier:bundle.bundleIdentifier];
        if (!server) {
            fputs("Unable to initialize the Emoji Input server.\n", stderr);
            return 1;
        }
        [app run];
    }
    return 0;
}
