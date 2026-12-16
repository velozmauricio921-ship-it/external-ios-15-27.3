#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

BOOL wq_auth_has_valid_session(void);
NSDate * _Nullable wq_auth_license_expiry_date(void);
NSString * _Nullable wq_auth_access_token(void);
NSURL * _Nullable wq_auth_api_endpoint(NSString *path);
NSString *wq_auth_device_id(void);

@interface WQAuthGateViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onAuthenticated)(NSURL *_Nullable pendingURL);
@property (nonatomic, copy, nullable) void (^onAuthenticationExpired)(void);
@property (nonatomic, copy, nullable) NSURL *pendingURL;
- (void)beginSessionMonitoring;
- (void)showSessionExpired;
@end

NS_ASSUME_NONNULL_END