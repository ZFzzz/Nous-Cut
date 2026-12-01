#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import "XiaohongshuImport.h"

static BOOL IsHTTPSURL(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"https"] && url.host.length &&
        !url.user && !url.password;
}

static BOOL IsStandardHTTPSURL(NSURL *url) {
    return IsHTTPSURL(url) && (!url.port || [url.port isEqualToNumber:@443]);
}

static BOOL IsXiaohongshuHost(NSString *host) {
    return [host isEqualToString:@"www.xiaohongshu.com"] || [host isEqualToString:@"xiaohongshu.com"];
}

static BOOL IsXiaohongshuShortHost(NSString *host) {
    return [@[@"xhslink.cn", @"www.xhslink.cn", @"xhslink.com", @"www.xhslink.com"] containsObject:host ?: @""];
}

BOOL IsXiaohongshuMediaURL(NSURL *url) {
    NSString *host = url.host.lowercaseString;
    return IsStandardHTTPSURL(url) && ([host hasSuffix:@".xhscdn.com"] ||
        IsXiaohongshuHost(host) || [host hasSuffix:@".xiaohongshu.com"]);
}

static NSString *XiaohongshuNoteID(NSURL *url) {
    if (!IsStandardHTTPSURL(url) || !IsXiaohongshuHost(url.host.lowercaseString)) return nil;
    NSRange match = [url.path rangeOfString:@"^/(explore|discovery/item)/[0-9a-f]{24}/?$"
        options:NSRegularExpressionSearch | NSCaseInsensitiveSearch];
    return match.location == NSNotFound ? nil : url.lastPathComponent.lowercaseString;
}

static BOOL IsXiaohongshuLogin(NSURL *url) {
    return IsXiaohongshuHost(url.host.lowercaseString) &&
        ([url.path isEqualToString:@"/login"] || [url.path isEqualToString:@"/login/"]);
}

static NSURL *OriginalNoteFromLogin(NSURL *url) {
    if (!IsXiaohongshuLogin(url)) return nil;
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
        if (![item.name isEqualToString:@"redirectPath"] || !item.value.length) continue;
        NSURL *base = [NSURL URLWithString:@"https://www.xiaohongshu.com"];
        NSURLComponents *target = [NSURLComponents componentsWithURL:[NSURL URLWithString:item.value relativeToURL:base].absoluteURL
            resolvingAgainstBaseURL:YES];
        if ([target.scheme.lowercaseString isEqualToString:@"http"]) target.scheme = @"https";
        if (XiaohongshuNoteID(target.URL)) return target.URL;
    }
    return nil;
}

static BOOL IsDouyinHost(NSString *host) {
    return [@[@"douyin.com", @"www.douyin.com", @"m.douyin.com", @"www.iesdouyin.com", @"iesdouyin.com"] containsObject:host ?: @""];
}

static NSString *DouyinVideoID(NSURL *url) {
    if (!IsStandardHTTPSURL(url) || !IsDouyinHost(url.host.lowercaseString)) return nil;
    if ([url.path rangeOfString:@"^/(share/)?video/[0-9]+/?$" options:NSRegularExpressionSearch].location != NSNotFound) {
        return url.lastPathComponent;
    }
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
        if ([item.name isEqualToString:@"modal_id"]) {
            return item.value.length && [item.value rangeOfString:@"^[0-9]+$" options:NSRegularExpressionSearch].location != NSNotFound ? item.value : nil;
        }
    }
    return nil;
}

static BOOL IsDouyinShortLink(NSURL *url) {
    return IsStandardHTTPSURL(url) && [url.host.lowercaseString isEqualToString:@"v.douyin.com"] &&
        [url.path rangeOfString:@"^/[a-zA-Z0-9_-]+/?$" options:NSRegularExpressionSearch].location != NSNotFound;
}

static BOOL IsSocialReferenceHost(NSString *host) {
    return IsXiaohongshuHost(host) || IsXiaohongshuShortHost(host) || IsDouyinHost(host) ||
        [host isEqualToString:@"v.douyin.com"];
}

@class ReferenceBrowserController;

@interface ReferenceFrameObserver : NSObject <WKScriptMessageHandler>
@property(nonatomic, weak) ReferenceBrowserController *browser;
@end

@interface ReferenceBrowserController : UIViewController <WKNavigationDelegate>
@property(nonatomic, strong) WKWebView *page;
@property(nonatomic, strong) NSURL *sharedURL;
@property(nonatomic, strong) NSURL *noteURL;
@property(nonatomic, strong) NSURL *directMediaURL;
@property(nonatomic, strong) UIBarButtonItem *importButton;
@property(nonatomic, strong) UILabel *instructions;
@property(nonatomic, strong) UIStackView *browserActions;
@property(nonatomic, strong) UIStackView *consentActions;
@property(nonatomic, strong) UIButton *loginDoneButton;
@property(nonatomic, copy) void (^completion)(NSURL *mediaURL, NSURL *pageURL);
@property(nonatomic, strong) NSMutableArray<WKFrameInfo *> *frames;
@property(nonatomic) BOOL checkingPlayback;
@property(nonatomic) BOOL authorized;
@property(nonatomic) BOOL waitingForLogin;
@property(nonatomic) BOOL confirmedLogin;
@property(nonatomic) BOOL xiaohongshu;
@property(nonatomic) BOOL douyin;
@end

@implementation ReferenceFrameObserver
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.frameInfo.mainFrame || !IsHTTPSURL(message.frameInfo.request.URL)) return;
    NSMutableArray *frames = self.browser.frames;
    if (frames.count >= 16) [frames removeObjectAtIndex:0];
    [frames addObject:message.frameInfo];
}
@end

@implementation ReferenceBrowserController

- (void)viewDidLoad {
    [super viewDidLoad];
    BOOL requiresLogin = self.xiaohongshu || self.douyin;
    self.title = self.xiaohongshu ? @"小红书" : self.douyin ? @"抖音" : @"参考网页";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消"
        style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.importButton = [[UIBarButtonItem alloc] initWithTitle:@"解析视频"
        style:UIBarButtonItemStyleDone target:self action:@selector(importVideo)];
    self.importButton.enabled = NO;
    self.navigationItem.rightBarButtonItem = self.importButton;
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.allowsInlineMediaPlayback = YES;
    if (!self.xiaohongshu && !self.douyin) {
        self.frames = [NSMutableArray new];
        ReferenceFrameObserver *observer = [ReferenceFrameObserver new];
        observer.browser = self;
        WKContentWorld *world = WKContentWorld.defaultClientWorld;
        [configuration.userContentController addScriptMessageHandler:observer contentWorld:world name:@"referenceFrame"];
        WKUserScript *registration = [[WKUserScript alloc] initWithSource:@"window.webkit.messageHandlers.referenceFrame.postMessage(null)"
            injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:NO inContentWorld:world];
        [configuration.userContentController addUserScript:registration];
    }
    self.page = [[WKWebView alloc] initWithFrame:CGRectZero configuration:configuration];
    self.page.navigationDelegate = self;

    self.instructions = [UILabel new];
    self.instructions.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.instructions.adjustsFontForContentSizeCategory = YES;
    self.instructions.textColor = UIColor.secondaryLabelColor;
    self.instructions.numberOfLines = 0;
    UIButton *login = [UIButton buttonWithType:UIButtonTypeSystem];
    [login setTitle:self.douyin ? @"登录抖音" : @"登录小红书" forState:UIControlStateNormal];
    [login addTarget:self action:@selector(openLogin) forControlEvents:UIControlEventTouchUpInside];
    UIButton *returnToNote = [UIButton buttonWithType:UIButtonTypeSystem];
    [returnToNote setTitle:requiresLogin ? @"已登录，返回原帖" : @"返回原网页" forState:UIControlStateNormal];
    [returnToNote addTarget:self action:requiresLogin ? @selector(confirmLogin) : @selector(openOriginal)
        forControlEvents:UIControlEventTouchUpInside];
    self.loginDoneButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.loginDoneButton setTitle:@"已登录或无需登录" forState:UIControlStateNormal];
    [self.loginDoneButton addTarget:self action:@selector(confirmLogin) forControlEvents:UIControlEventTouchUpInside];
    self.loginDoneButton.enabled = NO;
    self.browserActions = [[UIStackView alloc] initWithArrangedSubviews:requiresLogin
        ? @[login, returnToNote] : @[returnToNote, self.loginDoneButton]];
    self.browserActions.distribution = UIStackViewDistributionFillEqually;
    NSLayoutConstraint *actionsHeight = [self.browserActions.heightAnchor constraintGreaterThanOrEqualToConstant:44];
    actionsHeight.priority = UILayoutPriorityDefaultHigh;
    actionsHeight.active = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.instructions, self.page, self.browserActions]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safeArea.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor constant:-12]
    ]];
    UIButtonConfiguration *buttonStyle = UIButtonConfiguration.filledButtonConfiguration;
    buttonStyle.title = [NSString stringWithFormat:@"同意并打开%@",self.title];
    UIButton *consent = [UIButton buttonWithConfiguration:buttonStyle primaryAction:nil];
    [consent addTarget:self action:@selector(continueToPlatform) forControlEvents:UIControlEventTouchUpInside];
    [consent.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    self.consentActions = [[UIStackView alloc] initWithArrangedSubviews:@[consent,[UIView new]]];
    self.consentActions.axis = UILayoutConstraintAxisVertical;
    [stack addArrangedSubview:self.consentActions];
    self.page.hidden = YES;
    self.browserActions.hidden = YES;
    self.navigationItem.rightBarButtonItem = nil;
    self.instructions.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    NSString *host = self.sharedURL.host;
    self.instructions.text = requiresLogin
        ? [NSString stringWithFormat:@"允许 Nous Cut 打开%@（%@）？请在官方网页自行登录。返回原帖并点「解析视频」后，才会开始生成模板。",self.title,host]
        : [NSString stringWithFormat:@"允许 Nous Cut 打开 %@？如果网页要求登录，请在该网站自行完成。点「解析视频」后，才会开始生成模板。",host];
}

- (void)continueToPlatform {
    self.authorized = YES;
    [self.consentActions removeFromSuperview];
    self.consentActions = nil;
    self.instructions.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.page.hidden = NO;
    self.browserActions.hidden = NO;
    self.navigationItem.leftBarButtonItem.title = @"关闭";
    self.navigationItem.rightBarButtonItem = self.importButton;
    if (self.xiaohongshu || self.douyin) [self openLogin];
    else [self openOriginal];
}

- (void)confirmLogin {
    if (!self.authorized || !self.completion) return;
    if (!self.xiaohongshu && !self.douyin) {
        if (!self.loginDoneButton.enabled) return;
        self.confirmedLogin = YES;
        self.loginDoneButton.enabled = NO;
        self.importButton.enabled = YES;
        self.instructions.text = @"播放要用的视频后，点「解析视频」。";
        return;
    }
    self.confirmedLogin = YES;
    [self openOriginal];
}

- (void)openOriginal {
    if (!self.authorized || !self.completion) return;
    self.waitingForLogin = NO;
    self.importButton.enabled = NO;
    self.instructions.text = self.xiaohongshu || self.douyin ? @"正在打开原帖…" : @"正在打开参考网页…";
    [self.page loadRequest:[NSURLRequest requestWithURL:(self.noteURL ?: self.sharedURL)
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:25]];
}

- (void)openLogin {
    if (!self.authorized || !self.completion) return;
    self.importButton.enabled = NO;
    self.waitingForLogin = YES;
    self.confirmedLogin = NO;
    self.instructions.text = @"请在官方网页完成登录，再点「已登录，返回原帖」。";
    NSURLComponents *login = [NSURLComponents componentsWithString:self.douyin ? @"https://www.douyin.com/" : @"https://www.xiaohongshu.com/login"];
    if (self.xiaohongshu && self.noteURL) login.queryItems = @[[NSURLQueryItem queryItemWithName:@"redirectPath" value:self.noteURL.absoluteString]];
    NSURL *url = login.URL;
    [self.page loadRequest:[NSURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:25]];
}

- (void)finishWithMediaURL:(NSURL *)mediaURL pageURL:(NSURL *)pageURL {
    void (^completion)(NSURL *, NSURL *) = self.completion;
    self.completion = nil;
    if (completion) [self dismissViewControllerAnimated:YES completion:^{ completion(mediaURL,pageURL); }];
}

- (void)cancel { [self finishWithMediaURL:nil pageURL:nil]; }

- (void)importVideo {
    if (!self.authorized || !self.completion || !self.importButton.enabled) return;
    if (self.directMediaURL) {
        [self finishWithMediaURL:self.directMediaURL pageURL:self.directMediaURL];
        return;
    }
    if (!self.confirmedLogin || self.waitingForLogin) return;
    if (self.xiaohongshu) [self importNoteVideo];
    else [self checkWebPlayback];
}

- (void)checkWebPlayback {
    NSURL *page = self.page.URL;
    if (self.checkingPlayback || !IsHTTPSURL(page) || !self.completion ||
        !self.confirmedLogin || self.waitingForLogin ||
        (self.douyin && ![DouyinVideoID(page) isEqualToString:DouyinVideoID(self.noteURL)])) return;
    self.checkingPlayback = YES;
    self.importButton.enabled = NO;
    dispatch_group_t group = dispatch_group_create();
    NSMutableDictionary<NSURL *, NSDictionary *> *candidates = [NSMutableDictionary new];
    __block BOOL sawVideo = NO;
    NSArray *frames = [@[NSNull.null] arrayByAddingObjectsFromArray:self.frames ?: @[]];
    for (id item in frames) {
        WKFrameInfo *frame = item == NSNull.null ? nil : item;
        NSURL *document = frame ? frame.request.URL : page;
        if (frame && IsSocialReferenceHost(document.host.lowercaseString)) continue;
        dispatch_group_enter(group);
        [self.page callAsyncJavaScript:
            @"return [...document.querySelectorAll('video')]"
             ".filter(video => video.videoWidth && !video.error && video.getClientRects().length && (!requirePlayed || video.played.length))"
             ".map(video => ({src:video.currentSrc, score:!video.paused && !video.ended ? 2 : video.played.length ? 1 : 0}));"
            arguments:@{@"requirePlayed":@(self.douyin)} inFrame:frame inContentWorld:WKContentWorld.defaultClientWorld
            completionHandler:^(id result, NSError *error) {
                if ([result isKindOfClass:NSArray.class]) {
                    for (NSDictionary *candidate in result) {
                        sawVideo = YES;
                        NSString *source = candidate[@"src"];
                        NSURL *media = source.length && source.length <= 8192 ? [NSURL URLWithString:source] : nil;
                        if (!IsHTTPSURL(media)) continue;
                        NSNumber *score = candidate[@"score"];
                        if (!candidates[media] || score.integerValue > [candidates[media][@"score"] integerValue]) {
                            candidates[media] = @{@"score":score,@"page":document};
                        }
                    }
                }
                dispatch_group_leave(group);
            }];
    }
    dispatch_group_notify(group,dispatch_get_main_queue(),^{
        self.checkingPlayback = NO;
        if (!self.completion || ![page isEqual:self.page.URL] || self.waitingForLogin || !self.confirmedLogin) return;
        self.importButton.enabled = YES;
        NSArray *sources = [candidates.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSURL *left, NSURL *right) {
            return [candidates[right][@"score"] compare:candidates[left][@"score"]];
        }];
        NSURL *best = sources.firstObject;
        if (best && (sources.count == 1 || ![candidates[best][@"score"] isEqual:candidates[sources[1]][@"score"]])) {
            [self finishWithMediaURL:best pageURL:candidates[best][@"page"]];
        } else {
            if (best) self.instructions.text = self.douyin ? @"请只播放原帖视频，再点「解析视频」。" :
                @"网页里有多个视频。请只播放要用的视频，再点「解析视频」。";
            else if (sawVideo) self.instructions.text = @"这个播放器未提供可直接导入的视频文件，可以上传本地视频。";
            else self.instructions.text = self.douyin ? @"没找到视频。请确认已登录并播放原帖视频，再点「解析视频」。" :
                @"没找到可导入的视频。请在网页播放视频，再点「解析视频」。";
        }
    });
}

- (void)importNoteVideo {
    NSURL *page = self.page.URL;
    NSString *noteID = XiaohongshuNoteID(self.noteURL);
    if (self.checkingPlayback || !self.confirmedLogin || self.waitingForLogin || !self.completion ||
        !noteID || ![noteID isEqualToString:XiaohongshuNoteID(page)]) return;
    self.checkingPlayback = YES;
    self.importButton.enabled = NO;
    [self.page callAsyncJavaScript:
        @"if (location.pathname.split('/').filter(Boolean).pop()?.toLowerCase() !== noteID) return null;"
         "const played = [...document.querySelectorAll('video')].filter(video => video.videoWidth && !video.error && video.getClientRects().length && video.played.length);"
         "const playing = played.filter(video => !video.paused && !video.ended);"
         "const sources = [...new Set((playing.length ? playing : played).map(video => video.currentSrc).filter(Boolean))];"
         "return sources.length === 1 ? sources[0] : null;"
        arguments:@{@"noteID":noteID} inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld
        completionHandler:^(id result, NSError *error) {
            self.checkingPlayback = NO;
            if (!self.completion || !self.confirmedLogin || self.waitingForLogin || ![page isEqual:self.page.URL]) return;
            self.importButton.enabled = YES;
            NSURL *mediaURL = [result isKindOfClass:NSString.class] && [result length] <= 4096 ? [NSURL URLWithString:result] : nil;
            if (IsXiaohongshuMediaURL(mediaURL)) {
                [self finishWithMediaURL:mediaURL pageURL:page];
                return;
            }
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"暂时无法导入"
                message:@"请先播放原帖视频再重试，也可以上传有权使用的本地视频。"
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        }];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    preferences:(WKWebpagePreferences *)preferences
    decisionHandler:(void (^)(WKNavigationActionPolicy, WKWebpagePreferences *))decisionHandler {
    if (!self.authorized || !self.completion) {
        decisionHandler(WKNavigationActionPolicyCancel,preferences);
        return;
    }
    NSURL *url = action.request.URL;
    NSString *host = url.host.lowercaseString;
    BOOL mainFrame = !action.targetFrame || action.targetFrame.mainFrame;
    BOOL allowed = IsHTTPSURL(url) || (!mainFrame && [url.scheme isEqualToString:@"about"]);
    if (self.xiaohongshu) {
        allowed = IsStandardHTTPSURL(url) && (!mainFrame || IsXiaohongshuHost(host) || IsXiaohongshuShortHost(host));
    } else if (self.douyin && mainFrame) {
        allowed = IsStandardHTTPSURL(url) && (IsDouyinHost(host) || IsDouyinShortLink(url));
        if (allowed && !self.noteURL && !self.waitingForLogin && DouyinVideoID(url)) self.noteURL = url;
    } else if (mainFrame && IsSocialReferenceHost(host)) {
        allowed = NO;
        self.importButton.enabled = NO;
        self.instructions.text = @"请关闭网页，粘贴抖音或小红书的原帖分享链接。";
    }
    if (self.xiaohongshu && allowed && mainFrame && !self.noteURL && XiaohongshuNoteID(url)) self.noteURL = url;
    if (self.xiaohongshu && allowed && mainFrame && IsXiaohongshuLogin(url)) {
        if (!self.noteURL) self.noteURL = OriginalNoteFromLogin(url);
        self.waitingForLogin = YES;
        self.confirmedLogin = NO;
        self.instructions.text = @"请在小红书完成登录，再点「已登录，返回原帖」。";
        preferences.preferredContentMode = WKContentModeDesktop;
    } else if (allowed && mainFrame) {
        preferences.preferredContentMode = self.douyin && self.waitingForLogin ? WKContentModeDesktop : WKContentModeMobile;
    }
    if (allowed && !action.targetFrame) [webView loadRequest:action.request];
    decisionHandler(allowed && action.targetFrame ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel,preferences);
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigationResponse
    decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSURLResponse *response = navigationResponse.response;
    NSString *mime = response.MIMEType.lowercaseString;
    BOOL knownFile = [@[@"mp4",@"mov",@"m4v"] containsObject:response.URL.pathExtension.lowercaseString];
    BOOL videoType = [mime hasPrefix:@"video/"] || [mime isEqualToString:@"application/mp4"];
    if (!self.xiaohongshu && !self.douyin && navigationResponse.forMainFrame && self.authorized && self.completion && IsHTTPSURL(response.URL) &&
        (videoType || ([mime isEqualToString:@"application/octet-stream"] && knownFile))) {
        self.directMediaURL = response.URL;
        self.title = response.URL.host;
        self.importButton.enabled = YES;
        self.instructions.text = @"已找到视频文件。点「解析视频」生成模板。";
        decisionHandler(WKNavigationResponsePolicyCancel);
        return;
    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(WKNavigation *)navigation {
    self.importButton.enabled = NO;
    self.directMediaURL = nil;
    self.loginDoneButton.enabled = NO;
    if (!self.xiaohongshu && !self.douyin) self.confirmedLogin = NO;
    [self.frames removeAllObjects];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (!self.xiaohongshu && !self.douyin) {
        if (!IsHTTPSURL(webView.URL)) return;
        self.title = webView.URL.host;
        self.loginDoneButton.enabled = !self.confirmedLogin;
        self.instructions.text = self.confirmedLogin ? @"播放要用的视频后，点「解析视频」。" :
            @"如需登录，请在网页自行完成，再点「已登录或无需登录」。";
        return;
    }
    NSString *videoID = self.douyin ? DouyinVideoID(webView.URL) : XiaohongshuNoteID(webView.URL);
    if (!self.noteURL && videoID && !self.waitingForLogin) self.noteURL = webView.URL;
    NSString *originalID = self.douyin ? DouyinVideoID(self.noteURL) : XiaohongshuNoteID(self.noteURL);
    BOOL atOriginal = [videoID isEqualToString:originalID];
    self.importButton.enabled = self.confirmedLogin && !self.waitingForLogin && atOriginal;
    if (!self.confirmedLogin) {
        self.instructions.text = @"请在官方网页完成登录，再点「已登录，返回原帖」。";
    } else if (self.importButton.enabled) {
        self.instructions.text = @"播放原帖视频后，点「解析视频」生成模板。";
    } else {
        self.instructions.text = @"未打开原帖。请点「已登录，返回原帖」重试。";
    }
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (!self.directMediaURL && error.code != NSURLErrorCancelled) {
        self.instructions.text = self.xiaohongshu ? @"小红书页面未加载。请检查网络后重试。" :
            self.douyin ? @"抖音页面加载失败。请检查网络后重试。" :
            @"参考网页未加载。请检查链接和网络，再点「返回原网页」。";
    }
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self webView:webView didFailProvisionalNavigation:navigation withError:error];
}

@end

@interface XiaohongshuBridge : NSObject <WKScriptMessageHandlerWithReply>
@property(nonatomic, weak) UIViewController *presenter;
@property(nonatomic) BOOL localStudio;
@end

@implementation XiaohongshuBridge

- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message
    replyHandler:(void (^)(id, NSString *))reply {
    NSURL *page = message.webView.URL;
    WKSecurityOrigin *origin = message.frameInfo.securityOrigin;
    NSInteger defaultPort = [page.scheme isEqualToString:@"https"] ? 443 : 80;
    BOOL sameOrigin = message.frameInfo.mainFrame && (self.localStudio
        ? [origin.protocol isEqualToString:@"file"] && page.isFileURL
        : [origin.protocol isEqualToString:page.scheme] && [origin.host isEqualToString:page.host] &&
            (origin.port ?: defaultPort) == (page.port.integerValue ?: defaultPort));
    NSURL *url = [message.body isKindOfClass:NSString.class] && [message.body length] <= 4096 ? [NSURL URLWithString:message.body] : nil;
    BOOL generic = self.localStudio && [message.name isEqualToString:@"referenceBrowser"];
    BOOL douyin = generic && (IsDouyinShortLink(url) || DouyinVideoID(url) != nil);
    if (generic && !douyin && IsSocialReferenceHost(url.host.lowercaseString)) {
        reply(nil, @"请粘贴抖音或小红书的原帖分享链接。");
        return;
    }
    BOOL validLink = generic ? IsHTTPSURL(url) :
        XiaohongshuNoteID(url) || (IsStandardHTTPSURL(url) && IsXiaohongshuShortHost(url.host.lowercaseString));
    if (!sameOrigin || !validLink || !self.presenter || self.presenter.presentedViewController) {
        reply(nil, generic ? @"无法打开参考网页，请检查链接后重试。" : @"无法打开小红书，请重试。");
        return;
    }
    ReferenceBrowserController *login = [ReferenceBrowserController new];
    login.xiaohongshu = !generic;
    login.douyin = douyin;
    login.sharedURL = url;
    if (XiaohongshuNoteID(url) || (login.douyin && DouyinVideoID(url))) login.noteURL = url;
    login.completion = ^(NSURL *mediaURL, NSURL *pageURL) {
        reply(mediaURL ? @{@"mediaURL":mediaURL.absoluteString,@"pageURL":pageURL.absoluteString ?: @""} : @{}, nil);
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:login];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self.presenter presentViewController:navigation animated:YES completion:nil];
}

@end

void InstallXiaohongshuImport(WKUserContentController *content, UIViewController *presenter, BOOL localStudio) {
    XiaohongshuBridge *bridge = [XiaohongshuBridge new];
    bridge.presenter = presenter;
    bridge.localStudio = localStudio;
    [content addScriptMessageHandlerWithReply:bridge contentWorld:WKContentWorld.pageWorld name:@"xiaohongshu"];
    if (localStudio) [content addScriptMessageHandlerWithReply:bridge contentWorld:WKContentWorld.pageWorld name:@"referenceBrowser"];
}

BOOL IsDouyinReferenceURL(NSURL *url) {
    if (!url) return NO;
    return IsDouyinShortLink(url) || DouyinVideoID(url) != nil;
}

BOOL IsXiaohongshuReferenceURL(NSURL *url) {
    if (!url) return NO;
    return XiaohongshuNoteID(url) != nil || (IsStandardHTTPSURL(url) && IsXiaohongshuShortHost(url.host.lowercaseString));
}

void PresentReferenceBrowser(UIViewController *presenter, NSURL *url, BOOL xiaohongshu, BOOL douyin,
                             void (^completion)(NSURL * _Nullable mediaURL, NSURL * _Nullable pageURL)) {
    if (!presenter || !url) {
        if (completion) completion(nil, nil);
        return;
    }
    UIViewController *top = presenter;
    while (top.presentedViewController) top = top.presentedViewController;
    ReferenceBrowserController *login = [ReferenceBrowserController new];
    login.xiaohongshu = xiaohongshu;
    login.douyin = douyin;
    login.sharedURL = url;
    if (XiaohongshuNoteID(url) || (douyin && DouyinVideoID(url))) login.noteURL = url;
    login.completion = ^(NSURL *mediaURL, NSURL *pageURL) {
        if (completion) completion(mediaURL, pageURL);
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:login];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [top presentViewController:navigation animated:YES completion:nil];
}

#ifndef NOUS_CUT_STANDALONE
static NSString *const ServerPreference = @"ConcatServerURL";

@interface ConcatViewController : UIViewController <WKNavigationDelegate, WKDownloadDelegate>
@property(nonatomic, strong) WKWebView *webView;
@property(nonatomic, strong) NSURL *serverURL;
@property(nonatomic, strong) NSMapTable<WKDownload *, NSURL *> *downloadFiles;
@property(nonatomic, strong) UIView *connectionView;
@property(nonatomic, strong) UILabel *connectionMessage;
@property(nonatomic, strong) UIButton *retryButton;
@property(nonatomic, strong) WKNavigation *connectionNavigation;
@property(nonatomic) BOOL retriedWebContent;
@end

@implementation ConcatViewController

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithWhite:10.0 / 255.0 alpha:1.0];
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.allowsInlineMediaPlayback = YES;
    InstallXiaohongshuImport(configuration.userContentController, self, NO);
    self.webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:configuration];
    self.webView.navigationDelegate = self;
    self.webView.translatesAutoresizingMaskIntoConstraints = NO;
    self.webView.opaque = NO;
    self.webView.backgroundColor = self.view.backgroundColor;
    self.webView.underPageBackgroundColor = self.view.backgroundColor;
    self.downloadFiles = [NSMapTable strongToStrongObjectsMapTable];
    [self.view addSubview:self.webView];

    UILayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.webView.topAnchor constraintEqualToAnchor:safeArea.topAnchor],
        [self.webView.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor],
        [self.webView.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor],
        [self.webView.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor]
    ]];

    NSString *savedURL = [NSUserDefaults.standardUserDefaults stringForKey:ServerPreference];
    NSString *defaultURL = [NSBundle.mainBundle objectForInfoDictionaryKey:ServerPreference];
    self.serverURL = [NSURL URLWithString:savedURL ?: defaultURL ?: @""];
    [self installConnectionView];
    [self connect];
}

- (void)installConnectionView {
    self.connectionView = [UIView new];
    self.connectionView.backgroundColor = self.view.backgroundColor;
    self.connectionView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.connectionView];

    UILabel *title = [UILabel new];
    title.text = @"Nous Cut";
    title.textColor = UIColor.labelColor;
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
    title.adjustsFontForContentSizeCategory = YES;
    self.connectionMessage = [UILabel new];
    self.connectionMessage.textColor = UIColor.secondaryLabelColor;
    self.connectionMessage.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.connectionMessage.adjustsFontForContentSizeCategory = YES;
    self.connectionMessage.numberOfLines = 0;
    self.connectionMessage.textAlignment = NSTextAlignmentCenter;
    self.retryButton = [UIButton buttonWithConfiguration:UIButtonConfiguration.filledButtonConfiguration primaryAction:nil];
    [self.retryButton setTitle:@"重试" forState:UIControlStateNormal];
    [self.retryButton addTarget:self action:@selector(retryConnection) forControlEvents:UIControlEventTouchUpInside];
    UIButton *changeAddress = [UIButton buttonWithType:UIButtonTypeSystem];
    [changeAddress setTitle:@"更改地址" forState:UIControlStateNormal];
    [changeAddress addTarget:self action:@selector(askForServer) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, self.connectionMessage, self.retryButton, changeAddress]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.connectionView addSubview:stack];
    UILayoutGuide *safeArea = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.connectionView.topAnchor constraintEqualToAnchor:safeArea.topAnchor],
        [self.connectionView.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor],
        [self.connectionView.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor],
        [self.connectionView.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor],
        [stack.centerXAnchor constraintEqualToAnchor:self.connectionView.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:self.connectionView.centerYAnchor],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.connectionView.leadingAnchor constant:24],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.connectionView.trailingAnchor constant:-24],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:360]
    ]];
}

- (void)showConnectionMessage:(NSString *)message {
    self.connectionMessage.text = message;
    self.connectionView.hidden = NO;
    self.webView.accessibilityElementsHidden = YES;
    self.retryButton.enabled = self.connectionNavigation == nil && self.serverURL.host.length > 0;
}

- (void)connect {
    self.connectionNavigation = nil;
    [self.webView stopLoading];
    if (!self.serverURL.host.length) {
        [self showConnectionMessage:@"请输入 Mac 上 Nous Cut 服务显示的地址。"];
        return;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:self.serverURL
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    WKNavigation *navigation = [self.webView loadRequest:request];
    if (!navigation) {
        [self showConnectionMessage:@"无法打开剪辑页面。请重试或更改地址。"];
        return;
    }
    self.connectionNavigation = navigation;
    [self showConnectionMessage:@"正在连接 Mac 上的剪辑服务…"];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) controller = weakSelf;
        if (controller.connectionNavigation != navigation) return;
        controller.connectionNavigation = nil;
        [controller.webView stopLoading];
        [controller showConnectionMessage:@"连接超时。请检查 Mac 服务和 Wi-Fi 后重试。"];
    });
}

- (void)retryConnection {
    self.retriedWebContent = NO;
    [self connect];
}

- (void)askForServer {
    if (self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"连接 Nous Cut"
        message:@"输入 Mac 上 Nous Cut 服务显示的地址。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = self.serverURL.absoluteString;
        field.placeholder = @"http://你的Mac.local:8774";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"连接" style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
        typeof(self) controller = weakSelf;
        UIAlertController *connectionAlert = weakAlert;
        NSString *text = [connectionAlert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *url = [NSURL URLWithString:text];
        BOOL http = [@[@"http", @"https"] containsObject:url.scheme.lowercaseString ?: @""];
        if (http && url.host.length && !url.user && !url.password) {
            controller.serverURL = url;
            [controller retryConnection];
        } else {
            controller.connectionNavigation = nil;
            [controller.webView stopLoading];
            [controller showConnectionMessage:@"请输入以 http:// 或 https:// 开头的完整地址。"];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (!navigation || navigation != self.connectionNavigation) return;
    self.connectionNavigation = nil;
    self.connectionView.hidden = YES;
    self.webView.accessibilityElementsHidden = NO;
    [NSUserDefaults.standardUserDefaults setObject:self.serverURL.absoluteString forKey:ServerPreference];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (!navigation || navigation != self.connectionNavigation) return;
    self.connectionNavigation = nil;
    [self showConnectionMessage:@"无法连接 Mac。请确认剪辑服务已启动、设备在同一 Wi-Fi，并允许访问局域网。"];
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self webView:webView didFailProvisionalNavigation:navigation withError:error];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (!self.retriedWebContent) {
        self.retriedWebContent = YES;
        [self connect];
        return;
    }
    self.connectionNavigation = nil;
    [self showConnectionMessage:@"剪辑页面已关闭。点重试重新打开。"];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSURL *url = action.request.URL;
    NSNumber *port = url.port ?: ([url.scheme.lowercaseString isEqualToString:@"https"] ? @443 : @80);
    NSNumber *serverPort = self.serverURL.port ?: ([self.serverURL.scheme.lowercaseString isEqualToString:@"https"] ? @443 : @80);
    BOOL sameOrigin = [url.scheme.lowercaseString isEqualToString:self.serverURL.scheme.lowercaseString]
        && [url.host.lowercaseString isEqualToString:self.serverURL.host.lowercaseString]
        && [port isEqualToNumber:serverPort];
    if (!sameOrigin) {
        decisionHandler(WKNavigationActionPolicyCancel);
    } else {
        decisionHandler(action.shouldPerformDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyAllow);
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigationResponse
    decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)navigationResponse.response;
    if (navigationResponse.forMainFrame && [response isKindOfClass:NSHTTPURLResponse.class] && response.statusCode >= 400) {
        self.connectionNavigation = nil;
        decisionHandler(WKNavigationResponsePolicyCancel);
        [self showConnectionMessage:@"Mac 服务没有接受此地址。请检查服务地址后重试。"];
        return;
    }
    decisionHandler(navigationResponse.canShowMIMEType ? WKNavigationResponsePolicyAllow : WKNavigationResponsePolicyDownload);
}

- (void)webView:(WKWebView *)webView navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

- (void)webView:(WKWebView *)webView navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download {
    download.delegate = self;
}

- (void)download:(WKDownload *)download decideDestinationUsingResponse:(NSURLResponse *)response
    suggestedFilename:(NSString *)suggestedFilename completionHandler:(void (^)(NSURL *))completionHandler {
    NSURL *directory = [NSFileManager.defaultManager.temporaryDirectory
        URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory
        withIntermediateDirectories:NO attributes:nil error:nil]) {
        completionHandler(nil);
        return;
    }
    NSURL *file = [directory URLByAppendingPathComponent:@"Concat.mp4"];
    [self.downloadFiles setObject:file forKey:download];
    completionHandler(file);
}

- (void)downloadDidFinish:(WKDownload *)download {
    NSURL *file = [self.downloadFiles objectForKey:download];
    [self.downloadFiles removeObjectForKey:download];
    if (!file) return;
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    share.completionWithItemsHandler = ^(__unused UIActivityType type, __unused BOOL completed,
        __unused NSArray *items, __unused NSError *error) {
        [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
    };
    [self presentViewController:share animated:YES completion:nil];
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)resumeData {
    NSURL *file = [self.downloadFiles objectForKey:download];
    [self.downloadFiles removeObjectForKey:download];
    if (file) [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"下载失败"
        message:@"请回到成片预览重试。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@interface ConcatSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation ConcatSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [ConcatViewController new];
    [self.window makeKeyAndVisible];
}

@end

@interface ConcatAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation ConcatAppDelegate
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(ConcatAppDelegate.class));
    }
}
#endif
