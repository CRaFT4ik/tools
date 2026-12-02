#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <ServiceManagement/ServiceManagement.h>

#include "motion.hpp"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

static NSString *const SmoothKey = @"SmoothMotion";
static NSString *const MinimumIntervalKey = @"MinimumInterval";
static NSString *const MaximumIntervalKey = @"MaximumInterval";
static NSString *const WorkStartKey = @"WorkStartHour";
static NSString *const WorkEndKey = @"WorkEndHour";

static double now() {
    return NSProcessInfo.processInfo.systemUptime;
}

static double idleSeconds() {
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState,
                                                 kCGAnyInputEventType);
}

static bool mouseButtonHeld() {
    for (unsigned button = 0; button < 32; ++button) {
        if (CGEventSourceButtonState(kCGEventSourceStateHIDSystemState,
                                     static_cast<CGMouseButton>(button))) {
            return true;
        }
    }
    return false;
}

static double randomFraction() {
    return arc4random() / 4294967296.0;
}

static NSString *formatInterval(int seconds) {
    if (seconds < 60) return [NSString stringWithFormat:@"%d с", seconds];
    return [NSString stringWithFormat:@"%d мин %d с", seconds / 60, seconds % 60];
}

static CGPoint smoothDestination(CGPoint start, CGRect bounds) {
    ScreenBounds screen{CGRectGetMinX(bounds), CGRectGetMinY(bounds),
                       CGRectGetMaxX(bounds) - 1, CGRectGetMaxY(bounds) - 1};
    MotionPoint origin{start.x, start.y};
    MotionPoint direction{};
    double available = 0;
    double preferredSpace = std::min(bounds.size.width, bounds.size.height) * 0.2;
    for (int attempt = 0; attempt < 16; ++attempt) {
        double angle = randomFraction() * 6.283185307179586;
        MotionPoint candidate{std::cos(angle), std::sin(angle)};
        double space = distanceToEdge(origin, candidate, screen);
        if (space > available) {
            available = space;
            direction = candidate;
        }
        if (available >= preferredSpace) break;
    }
    double distance = available * (0.30 + randomFraction() * 0.65);
    return CGPointMake(start.x + direction.x * distance, start.y + direction.y * distance);
}

static NSImage *statusIcon(BOOL running) {
    NSImage *image = [NSImage imageWithSize:NSMakeSize(19, 18)
                                   flipped:NO
                            drawingHandler:^BOOL(NSRect rect) {
        [NSColor.blackColor setStroke];
        NSBezierPath *moon = [NSBezierPath bezierPath];
        [moon moveToPoint:NSMakePoint(10, 15.5)];
        [moon curveToPoint:NSMakePoint(12.5, 4)
             controlPoint1:NSMakePoint(5, 10.1) controlPoint2:NSMakePoint(7.7, 4.7)];
        [moon curveToPoint:NSMakePoint(3, 5.5)
             controlPoint1:NSMakePoint(10, 1) controlPoint2:NSMakePoint(5, 1.7)];
        [moon curveToPoint:NSMakePoint(10, 15.5)
             controlPoint1:NSMakePoint(.4, 10) controlPoint2:NSMakePoint(3.9, 15.6)];
        [moon closePath];
        moon.lineWidth = 1.4;
        moon.lineJoinStyle = NSLineJoinStyleRound;
        [moon stroke];
        if (running) {
            [NSColor.blackColor setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(13.5, 10.5, 3.5, 3.5)] fill];
        }
        return YES;
    }];
    [image setTemplate:YES];
    return image;
}

@interface Unsleep : NSObject <NSApplicationDelegate, NSMenuDelegate>
- (instancetype)initWithCLI:(BOOL)cli smooth:(BOOL)smooth;
@end

@implementation Unsleep {
    BOOL _cli;
    BOOL _smooth;
    BOOL _sessionActive;
    BOOL _requested;
    BOOL _menuOpen;
    IOPMAssertionID _assertion;
    Schedule _schedule;
    IntervalRange _interval;
    WorkHours _hours;
    NSTimer *_poll;
    NSTimer *_animation;
    CGPoint _start;
    CGPoint _end;
    CGDirectDisplayID _display;
    double _startedAt;
    double _duration;
    NSStatusItem *_status;
    NSMenuItem *_pause;
    NSMenuItem *_motion;
    NSMenuItem *_login;
    NSMenuItem *_loginSettings;
    NSTextField *_intervalLabel;
    NSTextField *_hoursLabel;
    NSSlider *_minimumSlider;
    NSSlider *_maximumSlider;
    NSSlider *_startSlider;
    NSSlider *_endSlider;
}

- (instancetype)initWithCLI:(BOOL)cli smooth:(BOOL)smooth {
    if ((self = [super init])) {
        _cli = cli;
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        [defaults registerDefaults:@{
            MinimumIntervalKey: @(IntervalRange{}.minimum),
            MaximumIntervalKey: @(IntervalRange{}.maximum),
            WorkStartKey: @0, WorkEndKey: @24
        }];
        _smooth = cli ? smooth : [defaults boolForKey:SmoothKey];
        _interval = IntervalRange((int)[defaults integerForKey:MinimumIntervalKey],
                                  (int)[defaults integerForKey:MaximumIntervalKey]);
        _hours = WorkHours((int)[defaults integerForKey:WorkStartKey],
                           (int)[defaults integerForKey:WorkEndKey]);
        _sessionActive = YES;
        _assertion = kIOPMNullAssertionID;
    }
    return self;
}

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    [center addObserver:self selector:@selector(sessionChanged:)
                   name:NSWorkspaceSessionDidResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(sessionChanged:)
                   name:NSWorkspaceSessionDidBecomeActiveNotification object:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    if (!_cli) {
        _status = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        NSMenu *menu = [[NSMenu alloc] init];
        menu.delegate = self;
        _pause = [menu addItemWithTitle:@"" action:@selector(togglePause:) keyEquivalent:@""];
        _motion = [menu addItemWithTitle:@"Плавное движение" action:@selector(toggleMotion:) keyEquivalent:@""];
        [self addTimingControlsToMenu:menu];
        _login = [menu addItemWithTitle:@"" action:@selector(toggleLogin:) keyEquivalent:@""];
        _loginSettings = [menu addItemWithTitle:@"Настройки автозапуска…"
                                        action:@selector(openLoginSettings:) keyEquivalent:@""];
        _pause.target = self;
        _motion.target = self;
        _login.target = self;
        _loginSettings.target = self;
        [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *quit = [menu addItemWithTitle:@"Выход из Mac Unsleep"
                                          action:@selector(terminate:) keyEquivalent:@"q"];
        quit.target = NSApp;
        _status.menu = menu;
    }

    [self resume];
}

- (void)resume {
    _requested = YES;
    _schedule = Schedule{};
    _poll = [NSTimer timerWithTimeInterval:0.2 target:self
                                 selector:@selector(poll:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_poll forMode:NSRunLoopCommonModes];
    [self updatePower];
    [self syncMenu];
    if (_cli) fprintf(stderr, "Mac Unsleep запущен. Для выхода нажмите Ctrl+C.\n");
}

- (void)updatePower {
    NSInteger hour = [NSCalendar.autoupdatingCurrentCalendar component:NSCalendarUnitHour
                                                               fromDate:NSDate.date];
    if (!_hours.contains((int)hour)) {
        if (_assertion != kIOPMNullAssertionID) {
            [self releasePower];
            [self syncMenu];
        }
        return;
    }
    if (_assertion != kIOPMNullAssertionID) return;

    IOPMAssertionID assertion = kIOPMNullAssertionID;
    IOReturn result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep,
                                                 kIOPMAssertionLevelOn,
                                                 CFSTR("Mac Unsleep"), &assertion);
    if (result != kIOReturnSuccess) {
        if (_cli) {
            fprintf(stderr, "Не удалось запретить автоматический сон (0x%x).\n", (unsigned)result);
            exit(1);
        }
        [self pause];
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Не удалось запретить автоматический сон";
        alert.informativeText = [NSString stringWithFormat:@"Код IOKit 0x%x.", (unsigned)result];
        [alert runModal];
        return;
    }
    _assertion = assertion;
    _schedule = Schedule{};
    [self syncMenu];
}

- (void)stopAnimation {
    [_animation invalidate];
    _animation = nil;
}

- (void)releasePower {
    [self stopAnimation];
    if (_assertion != kIOPMNullAssertionID) {
        IOPMAssertionRelease(_assertion);
        _assertion = kIOPMNullAssertionID;
    }
}

- (void)pause {
    _requested = NO;
    [_poll invalidate];
    _poll = nil;
    [self releasePower];
    [self syncMenu];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self pause];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
}

- (void)sessionChanged:(NSNotification *)notification {
    _sessionActive = [notification.name isEqualToString:NSWorkspaceSessionDidBecomeActiveNotification];
    _schedule = Schedule{};
    if (!_sessionActive) [self stopAnimation];
}

- (void)poll:(NSTimer *)timer {
    [self updatePower];
    if (_assertion == kIOPMNullAssertionID || _menuOpen) return;
    double time = now();
    auto pickInterval = [range = _interval] {
        return range.minimum + arc4random_uniform(range.count());
    };
    if (!_schedule.ready(time, idleSeconds(), _sessionActive, _interval.minimum, pickInterval) ||
        _animation || mouseButtonHeld()) {
        return;
    }

    CGEventRef cursor = CGEventCreate(nullptr);
    if (!cursor) return;
    _start = CGEventGetLocation(cursor);
    CFRelease(cursor);
    uint32_t count = 0;
    if (CGGetDisplaysWithPoint(_start, 1, &_display, &count) != kCGErrorSuccess ||
        count == 0 || CGDisplayIsAsleep(_display)) {
        return;
    }

    CGRect bounds = CGDisplayBounds(_display);
    if (_smooth) {
        _end = smoothDestination(_start, bounds);
    } else {
        double dx = arc4random_uniform(2) ? 1 : -1;
        double x = _start.x + dx;
        if (x < CGRectGetMinX(bounds) + 1 || x >= CGRectGetMaxX(bounds) - 1) x = _start.x - dx;
        _end = CGPointMake(x, _start.y);
    }
    if (!CGRectContainsPoint(bounds, _end)) return;

    if (idleSeconds() < _interval.minimum || mouseButtonHeld()) return;
    _schedule.moved(time, pickInterval());
    if (!_smooth) {
        CGWarpMouseCursorPosition(_end);
        return;
    }
    _startedAt = time;
    double distance = std::hypot(_end.x - _start.x, _end.y - _start.y);
    _duration = smoothDuration(distance, _interval.minimum, randomFraction());
    _animation = [NSTimer timerWithTimeInterval:1.0 / 60 target:self
                                      selector:@selector(animate:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_animation forMode:NSRunLoopCommonModes];
}

- (void)animate:(NSTimer *)timer {
    if (!_sessionActive || idleSeconds() < _interval.minimum || mouseButtonHeld() ||
        !CGDisplayIsActive(_display) || CGDisplayIsAsleep(_display)) {
        [self stopAnimation];
        return;
    }
    double fraction = (now() - _startedAt) / _duration;
    double progress = smoothProgress(fraction);
    CGPoint position = CGPointMake(_start.x + (_end.x - _start.x) * progress,
                                   _start.y + (_end.y - _start.y) * progress);
    if (CGWarpMouseCursorPosition(position) != kCGErrorSuccess || fraction >= 1) {
        [self stopAnimation];
    }
}

- (void)syncMenu {
    if (_cli) return;
    BOOL running = _assertion != kIOPMNullAssertionID;
    _pause.title = _requested ? @"Приостановить" : @"Возобновить";
    _motion.state = _smooth ? NSControlStateValueOn : NSControlStateValueOff;
    _status.button.image = statusIcon(running);
    _status.button.toolTip = running ? @"Mac Unsleep работает" :
        (_requested ? @"Mac Unsleep вне часов работы" : @"Mac Unsleep на паузе");
    [_status.button setAccessibilityLabel:_status.button.toolTip];
}

- (NSSlider *)addSliderToView:(NSView *)view y:(CGFloat)y label:(NSString *)label
                     minimum:(int)minimum maximum:(int)maximum action:(SEL)action {
    NSTextField *caption = [NSTextField labelWithString:label];
    caption.frame = NSMakeRect(14, y + 2, 26, 18);
    [view addSubview:caption];

    NSSlider *slider = [NSSlider sliderWithValue:minimum minValue:minimum maxValue:maximum
                                         target:self action:action];
    slider.frame = NSMakeRect(43, y, 192, 22);
    slider.continuous = YES;
    [view addSubview:slider];
    return slider;
}

- (void)addTimingControlsToMenu:(NSMenu *)menu {
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *controls = [[NSMenuItem alloc] initWithTitle:@"Интервал и часы работы"
                                                    action:nil keyEquivalent:@""];
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 250, 146)];
    _intervalLabel = [NSTextField labelWithString:@""];
    _intervalLabel.frame = NSMakeRect(14, 122, 224, 18);
    [view addSubview:_intervalLabel];
    _minimumSlider = [self addSliderToView:view y:96 label:@"От"
                                 minimum:IntervalRange::lowerLimit maximum:IntervalRange::upperLimit
                                  action:@selector(changeInterval:)];
    _maximumSlider = [self addSliderToView:view y:74 label:@"До"
                                 minimum:IntervalRange::lowerLimit maximum:IntervalRange::upperLimit
                                  action:@selector(changeInterval:)];
    _hoursLabel = [NSTextField labelWithString:@""];
    _hoursLabel.frame = NSMakeRect(14, 51, 224, 18);
    [view addSubview:_hoursLabel];
    _startSlider = [self addSliderToView:view y:25 label:@"С"
                               minimum:0 maximum:23 action:@selector(changeHours:)];
    _endSlider = [self addSliderToView:view y:3 label:@"До"
                             minimum:0 maximum:24 action:@selector(changeHours:)];
    [_minimumSlider setAccessibilityLabel:@"Минимальный интервал, секунды"];
    [_maximumSlider setAccessibilityLabel:@"Максимальный интервал, секунды"];
    [_startSlider setAccessibilityLabel:@"Начало работы, часы"];
    [_endSlider setAccessibilityLabel:@"Конец работы, часы"];
    controls.view = view;
    [menu addItem:controls];
    [menu addItem:NSMenuItem.separatorItem];
    [self syncTimingControls];
}

- (void)syncTimingControls {
    _minimumSlider.integerValue = _interval.minimum;
    _maximumSlider.integerValue = _interval.maximum;
    _intervalLabel.stringValue = [NSString stringWithFormat:@"Интервал  %@ – %@",
                              formatInterval(_interval.minimum), formatInterval(_interval.maximum)];
    _startSlider.integerValue = _hours.start;
    _endSlider.integerValue = _hours.end;
    _hoursLabel.stringValue = [NSString stringWithFormat:@"Часы  %02d:00–%02d:00%@",
                              _hours.start, _hours.end, _hours.start == _hours.end ? @" (выкл.)" : @""];
}

- (void)changeInterval:(NSSlider *)sender {
    int value = (int)std::lround(sender.doubleValue);
    _interval = sender == _minimumSlider
        ? IntervalRange(value, std::max(value, _interval.maximum))
        : IntervalRange(std::min(value, _interval.minimum), value);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setInteger:_interval.minimum forKey:MinimumIntervalKey];
    [defaults setInteger:_interval.maximum forKey:MaximumIntervalKey];
    _schedule.reschedule(now(), _interval.minimum + arc4random_uniform(_interval.count()));
    [self syncTimingControls];
}

- (void)changeHours:(NSSlider *)sender {
    int value = (int)std::lround(sender.doubleValue);
    _hours = sender == _startSlider ? WorkHours(value, _hours.end) : WorkHours(_hours.start, value);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setInteger:_hours.start forKey:WorkStartKey];
    [defaults setInteger:_hours.end forKey:WorkEndKey];
    [self syncTimingControls];
    if (_requested) [self updatePower];
}

- (void)menuWillOpen:(NSMenu *)menu {
    _menuOpen = YES;
    [self stopAnimation];
}

- (void)menuDidClose:(NSMenu *)menu {
    _menuOpen = NO;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    _login.title = @"Запускать при входе";
    _login.state = status == SMAppServiceStatusEnabled ? NSControlStateValueOn :
                   status == SMAppServiceStatusRequiresApproval ? NSControlStateValueMixed :
                   NSControlStateValueOff;
    _loginSettings.hidden = status != SMAppServiceStatusRequiresApproval;
}

- (void)togglePause:(id)sender {
    if (!_requested) [self resume];
    else [self pause];
}

- (void)toggleMotion:(id)sender {
    [self stopAnimation];
    _smooth = !_smooth;
    [NSUserDefaults.standardUserDefaults setBool:_smooth forKey:SmoothKey];
    [self syncMenu];
}

- (void)openLoginSettings:(id)sender {
    [SMAppService openSystemSettingsLoginItems];
}

- (void)toggleLogin:(id)sender {
    SMAppService *service = SMAppService.mainAppService;
    SMAppServiceStatus status = service.status;
    BOOL registered = status == SMAppServiceStatusEnabled ||
                      status == SMAppServiceStatusRequiresApproval;
    NSError *error = nil;
    BOOL success = registered
        ? [service unregisterAndReturnError:&error] : [service registerAndReturnError:&error];
    if (!registered && service.status == SMAppServiceStatusRequiresApproval) {
        [self openLoginSettings:nil];
    } else if (!success) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Не удалось изменить автозапуск";
        alert.informativeText = error.localizedDescription ?: @"Проверьте настройки входа macOS.";
        [alert runModal];
    }
}

@end

int main(int argc, char **argv) {
    @autoreleasepool {
        BOOL cli = NO;
        BOOL smooth = NO;
        for (int i = 1; i < argc; ++i) {
            if (strcmp(argv[i], "--help") == 0) {
                puts("mac-unsleep [--cli] [--smooth]\n"
                     "  --cli     Запуск в терминале без значка в строке меню.\n"
                     "  --smooth  Плавное движение курсора в режиме --cli.");
                return 0;
            }
            if (strcmp(argv[i], "--cli") == 0) cli = YES;
            else if (strcmp(argv[i], "--smooth") == 0) smooth = YES;
            else if (strncmp(argv[i], "-psn_", 5) != 0) {
                fprintf(stderr, "Неизвестный параметр: %s\n", argv[i]);
                return 2;
            }
        }
        if (smooth && !cli) {
            fputs("Параметр --smooth требует --cli.\n", stderr);
            return 2;
        }
        NSString *lockPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mac-unsleep.lock"];
        int lock = open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
        if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0) {
            fputs("Mac Unsleep уже работает или не может получить блокировку.\n", stderr);
            if (lock >= 0) close(lock);
            return 1;
        }

        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:cli ? NSApplicationActivationPolicyProhibited :
                                      NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime))
        Unsleep *delegate = [[Unsleep alloc] initWithCLI:cli smooth:smooth];
        app.delegate = delegate;
        [app run];
        close(lock);
    }
    return 0;
}
