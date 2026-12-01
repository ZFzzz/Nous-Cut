#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

void InstallXiaohongshuImport(WKUserContentController *content, UIViewController *presenter, BOOL localStudio);
BOOL IsXiaohongshuMediaURL(NSURL * _Nullable url);
void PresentReferenceBrowser(UIViewController *presenter, NSURL *url, BOOL xiaohongshu, BOOL douyin,
                             void (^completion)(NSURL * _Nullable mediaURL, NSURL * _Nullable pageURL));
BOOL IsDouyinReferenceURL(NSURL * _Nullable url);
BOOL IsXiaohongshuReferenceURL(NSURL * _Nullable url);

NS_ASSUME_NONNULL_END
