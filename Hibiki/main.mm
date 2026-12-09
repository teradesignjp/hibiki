#import <AppKit/AppKit.h>
#import "Audio.hpp"

@interface Hibiki : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end

@implementation Hibiki {
    Audio _audio;
    NSWindow *_window;
    NSButton *_switch;
    NSButton *_compare;
    NSTextField *_status;
    NSPopUpButton *_presets;
    NSSlider *_sliders[3];
    NSTextField *_values[3];
    NSTimer *_watch;
    NSTimeInterval _started;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 530, 455)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Hibiki — Macの空間リバーブ";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;

    NSStackView *v = [NSStackView new];
    v.orientation = NSUserInterfaceLayoutOrientationVertical;
    v.alignment = NSLayoutAttributeLeading;
    v.spacing = 14;
    v.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = _window.contentView;
    [content addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:content.topAnchor constant:25],
        [v.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:26],
        [v.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-26],
        [v.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-20]
    ]];

    NSTextField *title = [NSTextField labelWithString:@"Hibiki"];
    title.font = [NSFont systemFontOfSize:33 weight:NSFontWeightBold];
    [v addArrangedSubview:title];
    [v setCustomSpacing:4 afterView:title];
    NSTextField *subtitle = [NSTextField labelWithString:@"いつもの音を、広い空間で聴く。"];
    subtitle.textColor = NSColor.secondaryLabelColor;
    subtitle.font = [NSFont systemFontOfSize:15];
    [v addArrangedSubview:subtitle];

    _presets = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [_presets addItemsWithTitles:@[@"小さな部屋", @"コンサートホール", @"大聖堂", @"カスタム"]];
    [_presets selectItemAtIndex:1];
    _presets.target = self;
    _presets.action = @selector(preset:);
    [_presets setAccessibilityLabel:@"空間プリセット"];
    NSStackView *presets = [NSStackView stackViewWithViews:@[
        [NSTextField labelWithString:@"空間プリセット"], _presets]];
    presets.spacing = 12;
    [v addArrangedSubview:presets];

    NSArray<NSString *> *labels = @[@"残響の強さ", @"左右の広がり", @"残響時間"];
    const double min[] = {0, 0, .4}, max[] = {.65, 1.5, 6}, initial[] = {.32, 1.15, 2.4};
    for (int i = 0; i < 3; ++i) {
        NSTextField *label = [NSTextField labelWithString:labels[i]];
        [label.widthAnchor constraintEqualToConstant:105].active = YES;
        _sliders[i] = [NSSlider sliderWithValue:initial[i] minValue:min[i] maxValue:max[i]
                                          target:self action:@selector(changed:)];
        _sliders[i].continuous = YES;
        [_sliders[i] setAccessibilityLabel:labels[i]];
        [_sliders[i].widthAnchor constraintGreaterThanOrEqualToConstant:230].active = YES;
        _values[i] = [NSTextField labelWithString:@""];
        _values[i].font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        _values[i].alignment = NSTextAlignmentRight;
        [_values[i].widthAnchor constraintEqualToConstant:70].active = YES;
        NSStackView *row = [NSStackView stackViewWithViews:@[label, _sliders[i], _values[i]]];
        row.spacing = 12;
        [v addArrangedSubview:row];
    }
    [self syncSettings];

    _switch = [NSButton buttonWithTitle:@"効果を開始" target:self action:@selector(toggle:)];
    _switch.bezelStyle = NSBezelStyleRounded;
    _compare = [NSButton checkboxWithTitle:@"残響なしで比較" target:self action:@selector(compare:)];
    _compare.enabled = NO;
    NSStackView *buttons = [NSStackView stackViewWithViews:@[_switch, _compare]];
    buttons.spacing = 14;
    [v addArrangedSubview:buttons];

    _status = [NSTextField wrappingLabelWithString:@"停止中 · ブラウザーなどで音を流してから開始してください。"];
    _status.maximumNumberOfLines = 4;
    _status.textColor = NSColor.secondaryLabelColor;
    [v addArrangedSubview:_status];
    [_status.widthAnchor constraintEqualToAnchor:v.widthAnchor].active = YES;
    NSTextField *privacy = [NSTextField labelWithString:@"Mac内で処理 · 録音・ファイル保存・ネット送信なし"];
    privacy.font = [NSFont systemFontOfSize:11];
    privacy.textColor = NSColor.tertiaryLabelColor;
    [v addArrangedSubview:privacy];

    NSMenu *menuBar = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [menuBar addItem:appItem];
    appItem.submenu = [[NSMenu alloc] initWithTitle:@"Hibiki"];
    [appItem.submenu addItemWithTitle:@"Hibikiを終了" action:@selector(terminate:) keyEquivalent:@"q"];
    NSApp.mainMenu = menuBar;
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)syncSettings {
    _audio.wet.store(_sliders[0].floatValue);
    _audio.spread.store(_sliders[1].floatValue);
    _audio.seconds.store(_sliders[2].floatValue);
    _values[0].stringValue = [NSString stringWithFormat:@"%.0f%%", 100 * _sliders[0].doubleValue];
    _values[1].stringValue = [NSString stringWithFormat:@"%.0f%%", 100 * _sliders[1].doubleValue];
    _values[2].stringValue = [NSString stringWithFormat:@"%.1f 秒", _sliders[2].doubleValue];
}
- (void)preset:(id)sender {
    (void)sender;
    const double settings[][3] = {{.17, .75, .8}, {.32, 1.15, 2.4}, {.43, 1.4, 4.8}};
    NSInteger i = _presets.indexOfSelectedItem;
    if (i < 0 || i >= 3) return;
    for (int j = 0; j < 3; ++j) _sliders[j].doubleValue = settings[i][j];
    [self syncSettings];
}
- (void)changed:(id)sender {
    (void)sender;
    [_presets selectItemAtIndex:3];
    [self syncSettings];
}
- (void)compare:(id)sender {
    (void)sender;
    _audio.bypass.store(_compare.state == NSControlStateValueOn);
}
- (void)stopWithMessage:(NSString *)message {
    [_watch invalidate]; _watch = nil;
    _audio.stop();
    _switch.title = @"効果を開始";
    _compare.enabled = NO;
    _compare.state = NSControlStateValueOff;
    _audio.bypass.store(false);
    _status.stringValue = message;
}
- (void)tick:(NSTimer *)timer {
    (void)timer;
    if (_audio.moved()) {
        [self stopWithMessage:@"出力が変わったため停止しました。新しい出力で開始し直してください。"];
    } else if (_audio.invalidBuffers() || _audio.stalled()) {
        [self stopWithMessage:@"音声経路が途切れたため停止しました。権限と出力先を確認して再試行してください。"];
    } else if (_audio.hasSignal()) {
        _status.stringValue = @"処理中 · 停止すると通常の再生に戻ります。";
    } else if (NSProcessInfo.processInfo.systemUptime - _started >= 20.) {
        [self stopWithMessage:@"音声を検出できず停止しました。音を再生し、システム音声の権限を確認して再試行してください。"];
    }
}
- (void)toggle:(id)sender {
    (void)sender;
    if (_audio.active()) {
        [self stopWithMessage:@"停止中 · 通常の再生に戻しました。"];
        return;
    }
    NSString *error = _audio.start();
    if (error) { _status.stringValue = error; return; }
    _switch.title = @"効果を停止";
    _compare.enabled = YES;
    _status.stringValue = @"音声を待っています。初回はシステム音声へのアクセスを許可してください。";
    _started = NSProcessInfo.processInfo.systemUptime;
    _watch = [NSTimer timerWithTimeInterval:.5 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_watch forMode:NSRunLoopCommonModes];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { (void)app; return YES; }
- (void)applicationWillTerminate:(NSNotification *)note { (void)note; [_watch invalidate]; _audio.stop(); }
@end

int main() {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) Hibiki *delegate = [Hibiki new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
