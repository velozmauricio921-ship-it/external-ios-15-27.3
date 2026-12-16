#import "WQAuthGate.h"
#import "WQUI.h"
#import "WQTheme.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <math.h>
#import <objc/runtime.h>

static NSString *const kWQAuthRememberKey = @"WQKeyAuthRememberLicense";
static NSString *const kWQAuthLicenseService = @"cz.kolbi.wqfiles.keyauth.license";
static NSString *const kWQAuthLicenseAccount = @"license";
static NSString *const kWQAuthHardwareIDService = @"cz.kolbi.wqfiles.keyauth.hwid";
static NSString *const kWQAuthHardwareIDAccount = @"device-id";
static NSString *const kWQAuthConfirmationService = @"cz.kolbi.wqfiles.keyauth.confirmation";
static NSString *const kWQAuthConfirmationAccount = @"validated-license";
static NSString *const kWQAuthAccessTokenService = @"cz.kolbi.wqfiles.backend.access-token";
static NSString *const kWQAuthAccessTokenAccount = @"access-token";
static NSString *const kWQAuthRuntimeSignatureKey = @"WQKeyAuthRuntimeSignature";
static NSString *const kWQAuthValidatedKey = @"WQKeyAuthLicenseValidated";
static NSString *const kWQAuthStatusKey = @"WQKeyAuthLicenseStatus";
static NSString *const kWQAuthMessageKey = @"WQKeyAuthLicenseMessage";
static NSString *const kWQAuthExpiryKey = @"WQKeyAuthLicenseExpiry";
static const NSTimeInterval kWQAuthRecentValidationAge = 24 * 60 * 60;
static const NSTimeInterval kWQAuthRevalidationInterval = 60;

typedef void (^WQAuthCompletion)(BOOL valid, NSString *message, BOOL definitiveFailure);

static NSString *wq_auth_config(NSString *key)
{
    id value = NSBundle.mainBundle.infoDictionary[key];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSDate *wq_auth_expiry(id value);
static NSDate *wq_auth_timeleft(id value);
static NSDictionary *wq_auth_confirmation(void);
static void wq_auth_ensure_runtime_state(void);
static BOOL wq_auth_should_force_logout(void);

static NSString *wq_auth_runtime_signature(void)
{
    NSString *material = [@[wq_auth_config(@"WQAuthAPIBaseURL"), wq_auth_config(@"WQAuthProfileID")]
                          componentsJoinedByString:@"|"];
    NSData *data = [material dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < sizeof(digest); i++) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static void wq_auth_delete_confirmation(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthConfirmationService,
        (__bridge id)kSecAttrAccount: kWQAuthConfirmationAccount,
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

static BOOL wq_auth_is_configured(void)
{
    wq_auth_ensure_runtime_state();
    return wq_auth_config(@"WQAuthProfileID").length &&
        wq_auth_api_endpoint(@"api/v1/auth/validate") != nil;
}

NSURL *wq_auth_api_endpoint(NSString *path)
{
    NSString *baseText = wq_auth_config(@"WQAuthAPIBaseURL");
    NSURLComponents *base = [NSURLComponents componentsWithString:baseText];
    if (![base.scheme.lowercaseString isEqualToString:@"https"] || !base.host.length ||
        base.user.length || base.password.length || base.query.length || base.fragment.length ||
        (base.path.length && ![base.path isEqualToString:@"/"])) return nil;
    NSString *cleanPath = [path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    if (!cleanPath.length || [cleanPath containsString:@".."] || [cleanPath containsString:@"?"] || [cleanPath containsString:@"#"]) return nil;
    base.path = [@"/" stringByAppendingString:cleanPath];
    return base.URL;
}

static NSString *wq_auth_saved_access_token(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthAccessTokenService,
        (__bridge id)kSecAttrAccount: kWQAuthAccessTokenAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result) return nil;
    NSData *data = CFBridgingRelease(result);
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSString *wq_auth_access_token(void)
{
    return wq_auth_saved_access_token();
}

static void wq_auth_store_access_token(NSString *token)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthAccessTokenService,
        (__bridge id)kSecAttrAccount: kWQAuthAccessTokenAccount,
    };
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: [token dataUsingEncoding:NSUTF8StringEncoding],
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
}

static void wq_auth_delete_access_token(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthAccessTokenService,
        (__bridge id)kSecAttrAccount: kWQAuthAccessTokenAccount,
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

static NSString *wq_auth_keychain_hardware_id(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthHardwareIDService,
        (__bridge id)kSecAttrAccount: kWQAuthHardwareIDAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result) return nil;
    NSData *data = CFBridgingRelease(result);
    NSString *saved = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return [[[NSUUID alloc] initWithUUIDString:saved] UUIDString];
}

static BOOL wq_auth_store_keychain_hardware_id(NSString *identifier)
{
    NSData *data = [identifier dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthHardwareIDService,
        (__bridge id)kSecAttrAccount: kWQAuthHardwareIDAccount,
    };
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    return status == errSecSuccess;
}

static NSString *wq_auth_hardware_id(void)
{
    static NSObject *lock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ lock = [NSObject new]; });
    @synchronized (lock) {
        static NSString *hardwareID;
        if (hardwareID.length) return hardwareID;

        hardwareID = wq_auth_keychain_hardware_id();
        if (!hardwareID.length) {
            NSString *confirmed = wq_auth_confirmation()[@"hardwareID"];
            hardwareID = [[[NSUUID alloc] initWithUUIDString:confirmed] UUIDString];
        }
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        if (!hardwareID.length) hardwareID = UIDevice.currentDevice.identifierForVendor.UUIDString;
        if (!hardwareID.length) {
            NSString *legacy = [defaults stringForKey:@"WQKeyAuthHardwareID"];
            hardwareID = [[[NSUUID alloc] initWithUUIDString:legacy] UUIDString];
        }
        if (!hardwareID.length) hardwareID = NSUUID.UUID.UUIDString;
        if (!wq_auth_store_keychain_hardware_id(hardwareID))
            [defaults setObject:hardwareID forKey:@"WQKeyAuthHardwareID"];
        else
            [defaults removeObjectForKey:@"WQKeyAuthHardwareID"];
        return hardwareID;
    }
}

NSString *wq_auth_device_id(void)
{
    return wq_auth_hardware_id();
}

static NSString *wq_auth_saved_license(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthLicenseService,
        (__bridge id)kSecAttrAccount: kWQAuthLicenseAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) return @"";
    NSData *data = CFBridgingRelease(result);
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static BOOL wq_auth_store_license(NSString *license)
{
    NSData *data = [license dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthLicenseService,
        (__bridge id)kSecAttrAccount: kWQAuthLicenseAccount,
    };
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    return status == errSecSuccess;
}

static void wq_auth_delete_license(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthLicenseService,
        (__bridge id)kSecAttrAccount: kWQAuthLicenseAccount,
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

static NSDictionary *wq_auth_confirmation(void)
{
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthConfirmationService,
        (__bridge id)kSecAttrAccount: kWQAuthConfirmationAccount,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result) return nil;
    NSData *data = CFBridgingRelease(result);
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static void wq_auth_store_confirmation(NSString *license)
{
    NSDictionary *confirmation = @{
        @"license": license,
        @"runtimeSignature": wq_auth_runtime_signature(),
        @"hardwareID": wq_auth_hardware_id(),
        @"validatedAt": @(NSDate.date.timeIntervalSince1970),
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:confirmation options:0 error:nil];
    if (!data) return;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kWQAuthConfirmationService,
        (__bridge id)kSecAttrAccount: kWQAuthConfirmationAccount,
    };
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
}

static void wq_auth_clear_session(void)
{
    wq_auth_delete_license();
    wq_auth_delete_confirmation();
    wq_auth_delete_access_token();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setBool:NO forKey:kWQAuthRememberKey];
    [defaults removeObjectForKey:kWQAuthValidatedKey];
    [defaults removeObjectForKey:kWQAuthStatusKey];
    [defaults removeObjectForKey:kWQAuthMessageKey];
    [defaults removeObjectForKey:kWQAuthExpiryKey];
}

static void wq_auth_ensure_runtime_state(void)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *current = wq_auth_runtime_signature();
    NSString *previous = [defaults stringForKey:kWQAuthRuntimeSignatureKey];
    if (!previous) {
        [defaults setObject:current forKey:kWQAuthRuntimeSignatureKey];
    } else if (![previous isEqualToString:current]) {
        [defaults setObject:current forKey:kWQAuthRuntimeSignatureKey];
        wq_auth_clear_session();
    }
}

static BOOL wq_auth_session_is_valid(NSString *license)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *confirmation = wq_auth_confirmation();
    NSString *saved = wq_auth_saved_license();
    double validatedAt = [confirmation[@"validatedAt"] doubleValue];
    double now = NSDate.date.timeIntervalSince1970;
    if (![defaults boolForKey:kWQAuthValidatedKey] || ![saved isEqualToString:license] ||
        ![confirmation[@"license"] isEqualToString:license] ||
        ![confirmation[@"runtimeSignature"] isEqualToString:wq_auth_runtime_signature()] ||
        ![confirmation[@"hardwareID"] isEqualToString:wq_auth_hardware_id()] ||
        validatedAt <= 0 || now < validatedAt || now - validatedAt > kWQAuthRecentValidationAge ||
        wq_auth_should_force_logout()) return NO;
    NSDate *expiry = wq_auth_expiry([defaults stringForKey:kWQAuthExpiryKey]);
    return !expiry || expiry.timeIntervalSinceNow > 0;
}

BOOL wq_auth_has_valid_session(void)
{
    NSString *license = wq_auth_saved_license();
    return license.length > 0 && wq_auth_session_is_valid(license);
}

NSDate * _Nullable wq_auth_license_expiry_date(void)
{
    if (!wq_auth_has_valid_session()) return nil;
    return wq_auth_expiry([NSUserDefaults.standardUserDefaults stringForKey:kWQAuthExpiryKey]);
}

static BOOL wq_auth_should_force_logout(void)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![[defaults stringForKey:kWQAuthRuntimeSignatureKey] isEqualToString:wq_auth_runtime_signature()]) return YES;
    NSString *status = [defaults stringForKey:kWQAuthStatusKey].lowercaseString ?: @"";
    for (NSString *invalid in @[@"expired", @"expiration", @"invalid", @"revoked", @"banned", @"used", @"hwid"]) {
        if ([status containsString:invalid]) return YES;
    }
    NSDate *expiry = wq_auth_expiry([defaults stringForKey:kWQAuthExpiryKey]);
    return expiry && expiry.timeIntervalSinceNow <= 0;
}

static NSString *wq_auth_expiry_text(NSDate *date)
{
    if (!date) return @"";
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    return [formatter stringFromDate:date];
}

static void wq_auth_persist_result(NSString *license, BOOL valid, NSString *status, NSDate *expiry)
{
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    wq_auth_store_license(license);
    [defaults setBool:valid forKey:kWQAuthValidatedKey];
    [defaults setObject:status ?: @"unknown" forKey:kWQAuthStatusKey];
    [defaults setObject:wq_auth_expiry_text(expiry) forKey:kWQAuthExpiryKey];
    if (valid) wq_auth_store_confirmation(license);
    else {
        wq_auth_delete_confirmation();
        wq_auth_delete_access_token();
    }
}

static NSDate *wq_auth_response_expiry(NSDictionary *json, NSString *license, NSString *responseText)
{
    NSDictionary *info = [json[@"info"] isKindOfClass:NSDictionary.class] ? json[@"info"] : nil;
    NSArray *subscriptions = [info[@"subscriptions"] isKindOfClass:NSArray.class] ? info[@"subscriptions"] : nil;
    NSDictionary *first = [subscriptions.firstObject isKindOfClass:NSDictionary.class] ? subscriptions.firstObject : nil;
    for (NSString *key in @[@"expiry", @"expires", @"expires_at", @"expiration", @"expirationDate", @"expiration_date", @"expiresAt"]) {
        NSDate *date = wq_auth_expiry(json[key]);
        if (date) return date;
        date = wq_auth_expiry(info[key]);
        if (date) return date;
        date = wq_auth_expiry(first[key]);
        if (date) return date;
    }
    NSDate *timeleft = wq_auth_timeleft(first[@"timeleft"]);
    if (timeleft) return timeleft;

    NSString *upperLicense = license.uppercaseString;
    double duration = 0;
    NSString *unit = @"";
    if ([upperLicense containsString:@"MES"] || [upperLicense containsString:@"MONTH"]) { duration = 1; unit = @"month"; }
    else if ([upperLicense containsString:@"SEM"] || [upperLicense containsString:@"WEEK"]) { duration = 1; unit = @"week"; }
    else if ([upperLicense containsString:@"DIA"] || [upperLicense containsString:@"DAY"]) { duration = 1; unit = @"day"; }

    NSString *durationText = responseText ?: @"";
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"(\\d+(?:\\.\\d+)?)\\s*(days?|d|weeks?|w|months?|m|hours?|h|horas|dias|semanas|meses)" options:NSRegularExpressionCaseInsensitive error:nil];
    NSTextCheckingResult *match = [expression firstMatchInString:durationText options:0 range:NSMakeRange(0, durationText.length)];
    if (!match) {
        for (id value in json.allValues) {
            if (![value isKindOfClass:NSString.class]) continue;
            NSString *candidate = value;
            match = [expression firstMatchInString:candidate options:0 range:NSMakeRange(0, candidate.length)];
            if (match) { durationText = candidate; break; }
        }
    }
    if (match.numberOfRanges == 3) {
        NSString *amount = [durationText substringWithRange:[match rangeAtIndex:1]];
        NSString *unitText = [[durationText substringWithRange:[match rangeAtIndex:2]] lowercaseString];
        duration = amount.doubleValue;
        unit = ([unitText hasPrefix:@"m"] || [unitText containsString:@"mes"]) ? @"month"
             : ([unitText hasPrefix:@"w"] || [unitText containsString:@"sem"]) ? @"week"
             : ([unitText hasPrefix:@"h"] || [unitText containsString:@"hora"]) ? @"hour" : @"day";
    }
    if (duration <= 0 || !unit.length) return nil;

    NSDate *base = NSDate.date;
    for (NSString *key in @[@"created", @"created_at", @"creation", @"creation_date", @"date", @"used", @"used_at", @"lastlogin", @"last_login"]) {
        NSDate *candidate = wq_auth_expiry(json[key]);
        if (!candidate) candidate = wq_auth_expiry(info[key]);
        if (candidate) { base = candidate; break; }
    }
    if ([unit isEqualToString:@"month"]) {
        NSInteger wholeMonths = (NSInteger)floor(duration);
        NSDate *monthDate = wholeMonths > 0
            ? [[NSCalendar currentCalendar] dateByAddingUnit:NSCalendarUnitMonth value:wholeMonths toDate:base options:0] : base;
        return [monthDate dateByAddingTimeInterval:(duration - wholeMonths) * 30.0 * 86400.0];
    }
    double seconds = [unit isEqualToString:@"week"] ? 7 * 86400.0 : [unit isEqualToString:@"hour"] ? 3600.0 : 86400.0;
    return [base dateByAddingTimeInterval:duration * seconds];
}

static BOOL wq_auth_url_is_trusted(NSURL *url)
{
    NSURL *baseURL = wq_auth_api_endpoint(@"api/v1/auth/validate");
    if (!baseURL || !url) return NO;
    NSURLComponents *base = [NSURLComponents componentsWithURL:baseURL resolvingAgainstBaseURL:NO];
    NSURLComponents *candidate = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSInteger basePort = base.port ? base.port.integerValue : 443;
    NSInteger candidatePort = candidate.port ? candidate.port.integerValue : 443;
    return [candidate.scheme.lowercaseString isEqualToString:@"https"] &&
        [candidate.host.lowercaseString isEqualToString:base.host.lowercaseString] && basePort == candidatePort;
}

@interface WQAuthRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation WQAuthRedirectDelegate

- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler
{
    completionHandler(wq_auth_url_is_trusted(request.URL) ? request : nil);
}

@end

static NSURLSession *wq_auth_network_session(void)
{
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.URLCache = nil;
        configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        static WQAuthRedirectDelegate *redirectDelegate;
        redirectDelegate = [WQAuthRedirectDelegate new];
        session = [NSURLSession sessionWithConfiguration:configuration delegate:redirectDelegate delegateQueue:nil];
    });
    return session;
}

static NSMutableURLRequest *wq_auth_request(NSString *path, NSDictionary *body)
{
    NSURL *url = wq_auth_api_endpoint(path);
    if (!wq_auth_url_is_trusted(url)) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!data.length) return nil;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.HTTPBody = data;
    request.timeoutInterval = 20;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"BAIJ-STORE" forHTTPHeaderField:@"User-Agent"];
    return request;
}

static NSDate *wq_auth_expiry(id value)
{
    if ([value isKindOfClass:NSNumber.class]) {
        double number = [value doubleValue];
        if (number > 1000000000000.0) return [NSDate dateWithTimeIntervalSince1970:number / 1000.0];
        if (number > 1500000000.0) return [NSDate dateWithTimeIntervalSince1970:number];
        return [NSDate dateWithTimeIntervalSinceNow:number > 0 && number <= 31 ? number * 86400.0 : number];
    }
    if (![value isKindOfClass:NSString.class] || ![value length]) return nil;
    NSString *text = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSScanner *scanner = [NSScanner scannerWithString:text];
    double number = 0;
    if ([scanner scanDouble:&number] && scanner.isAtEnd) return wq_auth_expiry(@(number));
    NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
    iso.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *date = [iso dateFromString:text];
    if (!date) {
        iso.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        date = [iso dateFromString:text];
    }
    if (date) return date;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    for (NSString *format in @[@"yyyy-MM-dd HH:mm:ss", @"yyyy-MM-dd", @"dd/MM/yyyy", @"dd-MM-yyyy"]) {
        formatter.dateFormat = format;
        date = [formatter dateFromString:text];
        if (date) return date;
    }
    return nil;
}

static NSDate *wq_auth_timeleft(id value)
{
    double seconds = 0;
    if ([value isKindOfClass:NSNumber.class]) {
        seconds = [value doubleValue];
    } else if ([value isKindOfClass:NSString.class]) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        if (![scanner scanDouble:&seconds] || !scanner.isAtEnd) return nil;
    } else {
        return nil;
    }
    return isfinite(seconds) ? [NSDate dateWithTimeIntervalSinceNow:seconds] : nil;
}

static NSDictionary *wq_auth_json(NSData *data)
{
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static NSString *wq_auth_string(id value)
{
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return @"";
}

static BOOL wq_auth_boolean(id value, BOOL *recognized)
{
    if ([value isKindOfClass:NSNumber.class]) {
        if (recognized) *recognized = YES;
        return [value boolValue];
    }
    if ([value isKindOfClass:NSString.class]) {
        NSString *text = [[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
        if ([text isEqualToString:@"true"] || [text isEqualToString:@"1"] || [text isEqualToString:@"yes"]) {
            if (recognized) *recognized = YES;
            return YES;
        }
        if ([text isEqualToString:@"false"] || [text isEqualToString:@"0"] || [text isEqualToString:@"no"]) {
            if (recognized) *recognized = YES;
            return NO;
        }
    }
    if (recognized) *recognized = NO;
    return NO;
}

static void wq_auth_validate(NSString *license, WQAuthCompletion completion)
{
    wq_auth_ensure_runtime_state();
    if (!wq_auth_is_configured()) {
        completion(NO, @"El servidor de autenticación no está configurado para esta compilación.", YES);
        return;
    }
    NSString *cleanLicense = [license stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!cleanLicense.length) {
        completion(NO, @"Ingresa tu licencia.", YES);
        return;
    }

    NSMutableURLRequest *request = wq_auth_request(@"api/v1/auth/validate", @{
        @"profileId": wq_auth_config(@"WQAuthProfileID"),
        @"license": cleanLicense,
        @"hwid": wq_auth_hardware_id(),
    });
    if (!request) {
        completion(NO, @"La URL del servidor de autenticación no es válida.", YES);
        return;
    }
    [[wq_auth_network_session() dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSDictionary *json = data ? wq_auth_json(data) : nil;
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (error) {
            completion(NO, @"No se pudo conectar con el servidor de autenticación. Verifica tu conexión e inténtalo de nuevo.", NO);
            return;
        }
        if (!http || !wq_auth_url_is_trusted(http.URL)) {
            completion(NO, @"El servidor de autenticación respondió desde un origen no autorizado.", NO);
            return;
        }
        if (!json) {
            completion(NO, @"El servidor de autenticación devolvió una respuesta no válida.", NO);
            return;
        }
        BOOL successRecognized = NO;
        BOOL success = wq_auth_boolean(json[@"success"], &successRecognized);
        if (!successRecognized) {
            completion(NO, @"El servidor de autenticación devolvió un resultado no reconocido.", NO);
            return;
        }
        NSString *status = [[@[wq_auth_string(json[@"status"]), wq_auth_string(json[@"expiry"])] componentsJoinedByString:@" "] lowercaseString];
        NSString *message = [json[@"message"] isKindOfClass:NSString.class] ? json[@"message"] : @"Licencia inválida o expirada.";
        if (!success) {
            if (http.statusCode == 401) {
                wq_auth_persist_result(cleanLicense, NO, status.length ? status : @"invalid", nil);
                completion(NO, message, YES);
            } else {
                completion(NO, message, NO);
            }
            return;
        }
        if (http.statusCode < 200 || http.statusCode >= 300) {
            completion(NO, @"El servidor de autenticación no pudo validar la licencia.", NO);
            return;
        }
        NSString *token = [json[@"accessToken"] isKindOfClass:NSString.class] ? json[@"accessToken"] : nil;
        if (!token.length) {
            completion(NO, @"El servidor validó la licencia, pero no entregó una sesión segura.", NO);
            return;
        }
        NSString *serverHWID = [json[@"hwid"] isKindOfClass:NSString.class] ? json[@"hwid"] : @"";
        if (serverHWID.length && ![serverHWID isEqualToString:wq_auth_hardware_id()]) {
            wq_auth_persist_result(cleanLicense, NO, @"hwid_mismatch", nil);
            completion(NO, @"La licencia está vinculada a otro dispositivo.", YES);
            return;
        }
        NSDate *expiry = wq_auth_response_expiry(json, cleanLicense, message);
        if (expiry && expiry.timeIntervalSinceNow <= 0) {
            wq_auth_persist_result(cleanLicense, NO, @"expired", expiry);
            completion(NO, @"La licencia expiró.", YES);
            return;
        }
        wq_auth_persist_result(cleanLicense, YES, status.length ? status : @"valid", expiry);
        wq_auth_store_access_token(token);
        completion(YES, @"", NO);
    }] resume];
}

@interface WQAuthGateViewController ()
- (void)completeAuthenticationForLicense:(NSString *)license;
- (void)revalidateSession;
- (void)appDidBecomeActive:(NSNotification *)notification;
- (void)expireSessionWithMessage:(NSString *)message;
@end

@implementation WQAuthGateViewController {
    UITextField *_licenseField;
    UISwitch *_rememberSwitch;
    UIButton *_continueButton;
    UIButton *_visibilityButton;
    UIActivityIndicatorView *_spinner;
    UILabel *_statusLabel;
    BOOL _licenseVisible;
    BOOL _validating;
    BOOL _sessionCheckInFlight;
    NSString *_activeLicense;
    NSTimer *_sessionTimer;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    self.title = @"BAIJ STORE";
    self.view.backgroundColor = [UIColor colorWithRed:0.025 green:0.045 blue:0.075 alpha:1.0];
    self.view.tintColor = [UIColor colorWithRed:0.02 green:0.70 blue:0.82 alpha:1.0];
    [self buildInterface];
    BOOL configured = wq_auth_is_configured();
    _licenseField.enabled = configured;
    _continueButton.enabled = configured;
    if (!configured) {
        _statusLabel.text = WQLocalized(@"KeyAuth is not configured for this build.");
        _statusLabel.textColor = UIColor.systemRedColor;
        return;
    }
    BOOL remember = [NSUserDefaults.standardUserDefaults boolForKey:kWQAuthRememberKey];
    _rememberSwitch.on = remember;
    NSString *saved = remember ? wq_auth_saved_license() : @"";
    _licenseField.text = saved;
    if (saved.length && remember) {
        [self validateLicense:saved automatic:YES];
    }
}

- (void)buildInterface
{
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:scroll];
    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectZero];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 12;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon1024"]];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.layer.cornerRadius = 18;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.layer.borderWidth = 1;
    icon.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.16].CGColor;
    icon.clipsToBounds = YES;
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:72], [icon.heightAnchor constraintEqualToConstant:72],
    ]];
    UIView *logoRow = [UIView new];
    logoRow.translatesAutoresizingMaskIntoConstraints = NO;
    [logoRow addSubview:icon];
    [NSLayoutConstraint activateConstraints:@[
        [logoRow.heightAnchor constraintEqualToConstant:72],
        [icon.centerXAnchor constraintEqualToAnchor:logoRow.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:logoRow.centerYAnchor],
    ]];
    UILabel *title = [UILabel new];
    title.text = @"BAIJ STORE";
    title.font = [UIFont systemFontOfSize:25 weight:UIFontWeightBold];
    title.adjustsFontForContentSizeCategory = YES;
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = UIColor.whiteColor;
    title.numberOfLines = 1;
    UILabel *message = [UILabel new];
    message.text = WQLocalized(@"Activate your access key");
    message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    message.textColor = [UIColor colorWithWhite:1 alpha:0.64];
    message.numberOfLines = 0;
    message.textAlignment = NSTextAlignmentCenter;

    UILabel *keyLabel = [UILabel new];
    keyLabel.text = WQLocalized(@"Key").uppercaseString;
    keyLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    keyLabel.textColor = [UIColor colorWithRed:0.34 green:0.78 blue:0.88 alpha:1.0];
    keyLabel.adjustsFontForContentSizeCategory = YES;

    _licenseField = [UITextField new];
    _licenseField.borderStyle = UITextBorderStyleNone;
    _licenseField.placeholder = WQLocalized(@"Key");
    _licenseField.backgroundColor = [UIColor colorWithWhite:0 alpha:0.20];
    _licenseField.textColor = UIColor.whiteColor;
    _licenseField.tintColor = self.view.tintColor;
    _licenseField.layer.borderWidth = 1;
    _licenseField.layer.borderColor = [UIColor colorWithRed:0.24 green:0.66 blue:0.77 alpha:0.58].CGColor;
    _licenseField.layer.cornerRadius = 14;
    _licenseField.layer.cornerCurve = kCACornerCurveContinuous;
    _licenseField.clipsToBounds = YES;
    _licenseField.secureTextEntry = YES;
    _licenseField.autocorrectionType = UITextAutocorrectionTypeNo;
    _licenseField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _licenseField.returnKeyType = UIReturnKeyGo;
    _licenseField.accessibilityLabel = WQLocalized(@"Key");
    [_licenseField addTarget:self action:@selector(submit) forControlEvents:UIControlEventEditingDidEndOnExit];
    [_licenseField.heightAnchor constraintEqualToConstant:50].active = YES;
    UIImageView *keyIcon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon1024"]];
    keyIcon.contentMode = UIViewContentModeScaleAspectFit;
    keyIcon.frame = CGRectMake(0, 0, 22, 22);
    UIView *keyContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 42, 44)];
    keyIcon.center = CGPointMake(22, 22);
    [keyContainer addSubview:keyIcon];
    _licenseField.leftView = keyContainer;
    _licenseField.leftViewMode = UITextFieldViewModeAlways;
    _visibilityButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_visibilityButton setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
    _visibilityButton.tintColor = [UIColor colorWithWhite:1 alpha:0.72];
    _visibilityButton.frame = CGRectMake(0, 0, 44, 44);
    _visibilityButton.accessibilityLabel = WQLocalized(@"Show license");
    [_visibilityButton addTarget:self action:@selector(toggleLicenseVisibility) forControlEvents:UIControlEventTouchUpInside];
    _licenseField.rightView = _visibilityButton;
    _licenseField.rightViewMode = UITextFieldViewModeAlways;

    UIButtonConfiguration *button = [UIButtonConfiguration filledButtonConfiguration];
    button.title = WQLocalized(@"Activate key");
    button.image = [UIImage systemImageNamed:@"arrow.right"];
    button.imagePlacement = NSDirectionalRectEdgeTrailing;
    button.imagePadding = 8;
    button.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    button.baseBackgroundColor = [UIColor colorWithRed:0.02 green:0.68 blue:0.80 alpha:1.0];
    button.baseForegroundColor = UIColor.whiteColor;
    _continueButton = [UIButton buttonWithConfiguration:button primaryAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [self submit];
    }]];
    [_continueButton.heightAnchor constraintEqualToConstant:50].active = YES;
    _continueButton.accessibilityHint = WQLocalized(@"Activate your access key");

    _rememberSwitch = [UISwitch new];
    _rememberSwitch.onTintColor = [UIColor colorWithRed:0.02 green:0.68 blue:0.80 alpha:1.0];
    UILabel *rememberLabel = [UILabel new];
    rememberLabel.text = WQLocalized(@"Remember license on this device");
    rememberLabel.textColor = [UIColor colorWithWhite:1 alpha:0.86];
    rememberLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    rememberLabel.numberOfLines = 0;
    UIStackView *rememberRow = [[UIStackView alloc] initWithArrangedSubviews:@[rememberLabel, _rememberSwitch]];
    rememberRow.axis = UILayoutConstraintAxisHorizontal;
    rememberRow.alignment = UIStackViewAlignmentCenter;
    rememberRow.spacing = 12;

    UIStackView *progressRow = [[UIStackView alloc] initWithFrame:CGRectZero];
    progressRow.axis = UILayoutConstraintAxisVertical;
    progressRow.alignment = UIStackViewAlignmentCenter;
    progressRow.spacing = 7;
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.hidesWhenStopped = YES;
    _spinner.color = [UIColor colorWithRed:0.15 green:0.76 blue:0.91 alpha:1.0];
    _statusLabel = [UILabel new];
    _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _statusLabel.textColor = [UIColor colorWithWhite:1 alpha:0.72];
    _statusLabel.numberOfLines = 0;
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    [progressRow addArrangedSubview:_spinner];
    [progressRow addArrangedSubview:_statusLabel];

    UIStackView *form = [[UIStackView alloc] initWithArrangedSubviews:@[keyLabel, _licenseField, _continueButton, rememberRow, progressRow]];
    form.axis = UILayoutConstraintAxisVertical;
    form.alignment = UIStackViewAlignmentFill;
    form.spacing = 13;

    UIView *surface = [UIView new];
    surface.translatesAutoresizingMaskIntoConstraints = NO;
    surface.layer.cornerRadius = 21;
    surface.layer.cornerCurve = kCACornerCurveContinuous;
    surface.clipsToBounds = YES;
    surface.layer.borderWidth = 1;
    surface.layer.borderColor = [UIColor colorWithRed:0.12 green:0.58 blue:0.70 alpha:0.64].CGColor;
    surface.backgroundColor = [UIColor colorWithRed:0.035 green:0.075 blue:0.11 alpha:0.92];
    [surface addSubview:form];
    form.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [form.topAnchor constraintEqualToAnchor:surface.topAnchor constant:19],
        [form.bottomAnchor constraintEqualToAnchor:surface.bottomAnchor constant:-19],
        [form.leadingAnchor constraintEqualToAnchor:surface.leadingAnchor constant:17],
        [form.trailingAnchor constraintEqualToAnchor:surface.trailingAnchor constant:-17],
    ]];

    [stack addArrangedSubview:logoRow];
    [stack addArrangedSubview:title];
    [stack addArrangedSubview:message];
    [stack addArrangedSubview:surface];
    [scroll addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor], [scroll.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:28],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-28],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:22],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-22],
        [stack.centerXAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerXAnchor],
        [stack.widthAnchor constraintGreaterThanOrEqualToConstant:260],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:440],
    ]];
}

- (void)toggleLicenseVisibility
{
    NSString *license = _licenseField.text;
    _licenseVisible = !_licenseVisible;
    _licenseField.secureTextEntry = !_licenseVisible;
    _licenseField.text = license;
    NSString *symbol = _licenseVisible ? @"eye.slash" : @"eye";
    [_visibilityButton setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    _visibilityButton.accessibilityLabel = WQLocalized(_licenseVisible ? @"Hide license" : @"Show license");
}

- (void)submit
{
    [self validateLicense:_licenseField.text ?: @"" automatic:NO];
}

- (void)validateLicense:(NSString *)license automatic:(BOOL)automatic
{
    if (_validating) return;
    _validating = YES;
    _continueButton.enabled = NO;
    _licenseField.enabled = NO;
    _rememberSwitch.enabled = NO;
    _statusLabel.text = @"Validando licencia con KeyAuth…";
    _statusLabel.textColor = UIColor.secondaryLabelColor;
    [_spinner startAnimating];
    __weak typeof(self) weakSelf = self;
    wq_auth_validate(license, ^(BOOL valid, NSString *message, BOOL definitiveFailure) {
        dispatch_async(dispatch_get_main_queue(), ^{
            WQAuthGateViewController *screen = weakSelf;
            if (!screen) return;
            screen->_validating = NO;
            [screen->_spinner stopAnimating];
            screen->_continueButton.enabled = YES;
            screen->_licenseField.enabled = YES;
            screen->_rememberSwitch.enabled = YES;
            if (!valid) {
                NSString *saved = wq_auth_saved_license();
                NSString *cleanLicense = [license stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (definitiveFailure && (automatic || [saved isEqualToString:cleanLicense])) {
                    wq_auth_delete_license();
                    [NSUserDefaults.standardUserDefaults setBool:NO forKey:kWQAuthRememberKey];
                    screen->_rememberSwitch.on = NO;
                }
                screen->_statusLabel.text = message;
                screen->_statusLabel.textColor = UIColor.systemRedColor;
                return;
            }
            BOOL remember = screen->_rememberSwitch.isOn;
            [NSUserDefaults.standardUserDefaults setBool:remember forKey:kWQAuthRememberKey];
            [screen completeAuthenticationForLicense:[license stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
        });
    });
}

- (void)completeAuthenticationForLicense:(NSString *)license
{
    NSString *cleanLicense = [license stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![wq_auth_saved_license() isEqualToString:cleanLicense] ||
        !wq_auth_session_is_valid(cleanLicense) || !wq_auth_access_token().length) {
        wq_auth_clear_session();
        _activeLicense = nil;
        _rememberSwitch.on = NO;
        _licenseField.text = @"";
        _statusLabel.text = @"La sesión de KeyAuth no es válida. Activa una licencia válida.";
        _statusLabel.textColor = UIColor.systemRedColor;
        return;
    }
    _activeLicense = [license copy];
    [self beginSessionMonitoring];
    void (^authenticated)(NSURL *) = self.onAuthenticated;
    NSURL *pendingURL = self.pendingURL;
    self.pendingURL = nil;
    if (authenticated) authenticated(pendingURL);
}

- (void)beginSessionMonitoring
{
    if (!_activeLicense.length || _sessionTimer.valid) return;
    _sessionTimer = [NSTimer scheduledTimerWithTimeInterval:kWQAuthRevalidationInterval target:self
        selector:@selector(revalidateSession) userInfo:nil repeats:YES];
}

- (void)appDidBecomeActive:(__unused NSNotification *)notification
{
    if (_activeLicense.length) [self revalidateSession];
}

- (void)dealloc
{
    [_sessionTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)revalidateSession
{
    if (_sessionCheckInFlight || !_activeLicense.length) return;
    if (wq_auth_should_force_logout()) {
        [self expireSessionWithMessage:@"La licencia venció o fue revocada. Inicia sesión de nuevo."];
        return;
    }
    NSString *license = [_activeLicense copy];
    BOOL recentConfirmation = wq_auth_session_is_valid(license);
    _sessionCheckInFlight = YES;
    __weak typeof(self) weakSelf = self;
    wq_auth_validate(license, ^(BOOL valid, NSString *message, BOOL definitiveFailure) {
        dispatch_async(dispatch_get_main_queue(), ^{
            WQAuthGateViewController *screen = weakSelf;
            if (!screen) return;
            screen->_sessionCheckInFlight = NO;
            if (valid) return;
            if (definitiveFailure || !recentConfirmation) {
                [screen expireSessionWithMessage:message.length ? message : @"La sesión de KeyAuth ya no es válida. Inicia sesión de nuevo."];
            }
        });
    });
}

- (void)expireSessionWithMessage:(NSString *)message
{
    [_sessionTimer invalidate];
    _sessionTimer = nil;
    _activeLicense = nil;
    wq_auth_clear_session();
    _rememberSwitch.on = NO;
    _licenseField.text = @"";
    _statusLabel.text = message;
    _statusLabel.textColor = UIColor.systemRedColor;
    void (^expired)(void) = self.onAuthenticationExpired;
    if (expired) expired();
}

- (void)showSessionExpired
{
    [self expireSessionWithMessage:@"La sesión de KeyAuth venció. Inicia sesión de nuevo."];
}

@end