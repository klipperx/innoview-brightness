// innoview-brightness: keeps InnoView monitors at a chosen brightness over DDC/CI.
//   list       show external displays and which ones are recognised
//   get        print current brightness
//   test N     set brightness, then check it holds for 30 seconds
//   set N      set brightness once
//   watch N    reapply brightness after wake, reconnect or mode change, plus a
//              once-a-minute check for anything missed (run by launchd)
// Only VCP 0x10 (brightness) is ever written, and only to displays whose EDID name
// contains "InnoView". Levels are percentages of the maximum the monitor reports.
#import <AppKit/AppKit.h>
#import <IOKit/IOKitLib.h>

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t);
extern IOReturn IOAVServiceCopyEDID(IOAVServiceRef, CFDataRef *);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);

enum { kBrightness = 0x10 };

static void say(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *fmt, ...) {
    va_list a; va_start(a, fmt);
    NSString *m = [[NSString alloc] initWithFormat:fmt arguments:a]; va_end(a);
    NSDateFormatter *f = [NSDateFormatter new]; f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    printf("%s  %s\n", [f stringFromDate:NSDate.date].UTF8String, m.UTF8String);
    fflush(stdout);
}

// The display name lives in an 18-byte EDID descriptor tagged 0xFC.
static NSString *edidName(const uint8_t *e, size_t n) {
    for (size_t o = 54; n >= 128 && o <= 108; o += 18) {
        if (e[o] || e[o + 1] || e[o + 2] || e[o + 3] != 0xFC) continue;
        NSString *s = [[NSString alloc] initWithBytes:e + o + 5 length:13 encoding:NSISOLatin1StringEncoding];
        s = [s componentsSeparatedByString:@"\n"][0];
        return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    return @"";
}
static BOOL isInnoView(NSString *name) {
    return [name rangeOfString:@"innoview" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

// Calls block for every external display that can be opened.
static void eachDisplay(void (^block)(IOAVServiceRef av, NSString *name)) {
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(0, IOServiceMatching("DCPAVServiceProxy"), &it)) return;
    for (io_service_t s; (s = IOIteratorNext(it)); IOObjectRelease(s)) {
        id loc = CFBridgingRelease(IORegistryEntryCreateCFProperty(s, CFSTR("Location"), NULL, 0));
        if (![loc isEqual:@"External"]) continue;
        IOAVServiceRef av = IOAVServiceCreateWithService(NULL, s);
        if (!av) continue;
        CFDataRef edid = NULL;
        if (!IOAVServiceCopyEDID(av, &edid) && edid) block(av, edidName(CFDataGetBytePtr(edid), CFDataGetLength(edid)));
        if (edid) CFRelease(edid);
        CFRelease(av);
    }
    IOObjectRelease(it);
}
// Every InnoView currently attached, as retained IOAVService objects.
static NSArray *innoViews(void) {
    NSMutableArray *found = [NSMutableArray new];
    eachDisplay(^(IOAVServiceRef av, NSString *name) { if (isInnoView(name)) [found addObject:(__bridge id)av]; });
    return found;
}

static void buildGet(uint8_t p[4]) {
    p[0] = 0x82; p[1] = 0x01; p[2] = kBrightness;
    p[3] = 0x6E ^ 0x51 ^ p[0] ^ p[1] ^ p[2];
}
static void buildSet(uint8_t p[6], int v) {
    p[0] = 0x84; p[1] = 0x03; p[2] = kBrightness; p[3] = v >> 8; p[4] = v & 0xFF;
    p[5] = 0x6E ^ 0x51 ^ p[0] ^ p[1] ^ p[2] ^ p[3] ^ p[4];
}
typedef struct { int cur, max; } Level; // cur -1 = no valid reply
static Level parseReply(const uint8_t b[11]) {
    uint8_t x = 0x50; for (int i = 0; i < 10; i++) x ^= b[i];
    if (x != b[10] || b[2] != 0x02 || b[3] != 0 || b[4] != kBrightness) return (Level){-1, 100};
    int max = b[6] << 8 | b[7];
    return (Level){b[8] << 8 | b[9], max ? max : 100};
}
static int rawFor(int percent, int max) { return (percent * max + 50) / 100; }

static Level getLevel(id mon) {
    IOAVServiceRef av = (__bridge IOAVServiceRef)mon;
    for (int t = 0; t < 4; t++) {
        uint8_t p[4], b[11] = {0}; buildGet(p);
        IOReturn w = IOAVServiceWriteI2C(av, 0x37, 0x51, p, sizeof p); usleep(60000);
        IOReturn r = IOAVServiceReadI2C(av, 0x37, 0x51, b, sizeof b); usleep(40000);
        Level l = parseReply(b);
        if (!w && !r && l.cur >= 0) return l;
    }
    return (Level){-1, 100};
}
static BOOL setPercent(id mon, int percent, int max) { // YES = the monitor reads it back
    IOAVServiceRef av = (__bridge IOAVServiceRef)mon;
    for (int t = 0; t < 3; t++) {
        uint8_t p[6]; buildSet(p, rawFor(percent, max));
        IOReturn w = IOAVServiceWriteI2C(av, 0x37, 0x51, p, sizeof p); usleep(120000);
        Level l = getLevel(mon);
        if (!w && l.cur >= 0 && l.cur == rawFor(percent, l.max)) return YES;
        if (l.cur >= 0) max = l.max; // the first reading may have failed
    }
    return NO;
}
static NSString *show(Level l) { return l.cur < 0 ? @"unknown" : [NSString stringWithFormat:@"%d", (l.cur * 100 + l.max / 2) / l.max]; }

#pragma mark - watch

static int gTarget; static unsigned gRun; static NSMutableArray<NSDate *> *gArrivals; static NSDate *gPausedUntil; static BOOL gAsleep;
static const double kChecks[] = {1.5, 4, 8, 15}; // seconds after the event; late ones catch slow resets

static void check(unsigned run, int i, NSString *why) {
    if (run != gRun) return; // a newer event took over
    for (id mon in innoViews()) {
        Level l = getLevel(mon);
        if (i == 0 || l.cur != rawFor(gTarget, l.max)) {
            BOOL ok = setPercent(mon, gTarget, l.max);
            say(@"%@: brightness was %@, set to %d: %@", why, show(l), gTarget, ok ? @"ok" : @"not confirmed");
        }
    }
    if (++i < (int)(sizeof kChecks / sizeof *kChecks))
        dispatch_after(dispatch_time(0, (kChecks[i] - kChecks[i - 1]) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ check(run, i, why); });
}
static void trigger(NSString *why) {
    if (gPausedUntil && gPausedUntil.timeIntervalSinceNow > 0) return;
    unsigned run = ++gRun;
    dispatch_after(dispatch_time(0, kChecks[0] * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ check(run, 0, why); });
}
// Repeated reconnects suggest full brightness is overloading the cable: back off, don't loop.
static BOOL flapping(NSDate *now) {
    [gArrivals addObject:now];
    while (gArrivals.count && [now timeIntervalSinceDate:gArrivals[0]] > 120) [gArrivals removeObjectAtIndex:0];
    return gArrivals.count >= 10;
}
static void arrived(void *ctx, io_iterator_t it) {
    BOOL any = NO;
    for (io_service_t s; (s = IOIteratorNext(it)); IOObjectRelease(s)) {
        id loc = CFBridgingRelease(IORegistryEntryCreateCFProperty(s, CFSTR("Location"), NULL, 0));
        any |= [loc isEqual:@"External"];
    }
    if (!any) return;
    if (flapping(NSDate.date)) {
        gRun++; [gArrivals removeAllObjects];
        gPausedUntil = [NSDate dateWithTimeIntervalSinceNow:600];
        say(@"display keeps reconnecting; pausing 10 minutes (possible power shortage)");
        return;
    }
    trigger(@"display connected");
}
static void reconfigured(CGDirectDisplayID d, CGDisplayChangeSummaryFlags f, void *ctx) {
    if (f & (kCGDisplaySetModeFlag | kCGDisplayAddFlag | kCGDisplayEnabledFlag)) trigger(@"display mode changed");
}
// Safety net for resets that arrive without any event. Silent unless it corrects something.
static void backstop(void) {
    if (gAsleep || (gPausedUntil && gPausedUntil.timeIntervalSinceNow > 0)) return;
    static BOOL failing; // report a monitor that ignores us once, not every minute
    for (id mon in innoViews()) {
        Level l = getLevel(mon);
        if (l.cur < 0 || l.cur == rawFor(gTarget, l.max)) continue;
        BOOL ok = setPercent(mon, gTarget, l.max);
        if (ok || !failing) say(@"minute check: brightness was %@, set to %d: %@", show(l), gTarget, ok ? @"ok" : @"not confirmed");
        failing = !ok;
    }
}
static int watch(int target) {
    gTarget = target; gArrivals = [NSMutableArray new];
    say(@"watching, target %d", target);
    NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
    [nc addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { trigger(@"Mac woke"); }];
    [nc addObserverForName:NSWorkspaceScreensDidWakeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { gAsleep = NO; trigger(@"screens woke"); }];
    [nc addObserverForName:NSWorkspaceScreensDidSleepNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { gAsleep = YES; }];
    if (CGDisplayRegisterReconfigurationCallback(reconfigured, NULL)) say(@"could not subscribe to mode changes; relying on the minute check");
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(0, 60 * NSEC_PER_SEC), 60 * NSEC_PER_SEC, 10 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ backstop(); });
    dispatch_resume(timer);
    IONotificationPortRef port = IONotificationPortCreate(0);
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
    io_iterator_t it = 0;
    if (IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("DCPAVServiceProxy"), arrived, NULL, &it)) {
        say(@"could not subscribe to display events"); return 1;
    }
    arrived(NULL, it); // arms the notification and handles a monitor already attached
    CFRunLoopRun();
    dispatch_source_cancel(timer); // keeps the timer alive for the run loop's lifetime
    return 0;
}

#ifndef UNIT_TEST
static int setAll(int v) { // returns how many monitors failed, or -1 if none are attached
    NSArray *mons = innoViews(); int failed = 0;
    if (!mons.count) return -1;
    for (id mon in mons) {
        Level before = getLevel(mon); BOOL ok = setPercent(mon, v, before.max);
        say(@"brightness %@ -> %d: %@", show(before), v, ok ? @"confirmed by monitor" : @"NOT confirmed");
        failed += !ok;
    }
    return failed;
}
static int notFound(void) { fprintf(stderr, "No InnoView found. Run 'list' to see what is attached.\n"); return 1; }

int main(int argc, char **argv) { @autoreleasepool {
    NSString *cmd = argc > 1 ? @(argv[1]) : @"";
    if ([cmd isEqual:@"list"] && argc == 2) {
        __block int n = 0;
        eachDisplay(^(IOAVServiceRef av, NSString *name) {
            n++; printf("%s  %s\n", isInnoView(name) ? "InnoView   " : "not matched", name.length ? name.UTF8String : "(no name)");
        });
        if (!n) puts("No external displays found.");
        return 0;
    }
    if ([cmd isEqual:@"get"] && argc == 2) {
        NSArray *mons = innoViews(); if (!mons.count) return notFound();
        for (id mon in mons) puts(show(getLevel(mon)).UTF8String);
        return 0;
    }
    int v = -1; char *end = NULL;
    if (argc == 3) { long n = strtol(argv[2], &end, 10); if (*argv[2] && !*end && n >= 0 && n <= 100) v = (int)n; }
    if (v < 0 || ![@[@"set", @"test", @"watch"] containsObject:cmd]) {
        fprintf(stderr, "usage: innoview-brightness list | get | set 0-100 | test 0-100 | watch 0-100\n"); return 64;
    }
    if ([cmd isEqual:@"watch"]) return watch(v);
    NSUInteger count = innoViews().count;
    int failed = setAll(v);
    if (failed < 0) return notFound();
    if (failed || [cmd isEqual:@"set"]) return failed > 0;
    BOOL steady = YES;
    for (int i = 1; i <= 6; i++) {
        sleep(5);
        NSArray *mons = innoViews(); NSMutableArray *now = [NSMutableArray new];
        steady &= mons.count == count;
        for (id mon in mons) { Level l = getLevel(mon); [now addObject:show(l)]; steady &= l.cur >= 0 && l.cur == rawFor(v, l.max); }
        say(@"after %2ds: %@", i * 5, now.count ? [now componentsJoinedByString:@", "] : @"MONITOR DISAPPEARED");
    }
    puts(steady ? "RESULT: held steady" : "RESULT: did NOT hold steady");
    return !steady;
} }
#endif
