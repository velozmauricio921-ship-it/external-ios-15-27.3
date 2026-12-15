//
//  WQLocalization.h
//  BAIJ STORE
//
//  Shared runtime localization helpers. English source strings are the keys;
//  the <lang>.lproj tables supply the translations and en.lproj is the
//  identity fallback.
//
//  Keys and presentation text are different things. WQLocalized and every
//  helper that takes a key (wq_alert_controller, wq_alert_action, wq_alert,
//  WQLocalizedNullable) look the text up. Text that is already localized, or
//  raw data (file, plist key, column, app names, error strings), must be
//  wrapped in WQVerbatim so it is shown exactly as it is: in Italian "Date"
//  becomes "Data", which would otherwise be translated again to "Dati".
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// The language picked in BAIJ STORE' Settings is stored under this key. Its
// table is loaded directly, so the choice doesn't depend on iOS applying
// AppleLanguages at launch: an app run inside another app's process
// (LiveContainer) starts in the host's language whatever it stored (#77).
extern NSString *const WQLanguageDefaultsKey;

// The language whose table WQLocalized reads: the picked one when the app
// ships it, otherwise the one iOS launched the app in. Fixed at first use;
// a new pick applies at the next start.
NSString *WQLanguageInUse(void);

NSString *WQLocalized(NSString *key);
NSString *_Nullable WQLocalizedNullable(NSString *_Nullable text);
NSString *WQLocalizedFormat(NSString *key, ...) NS_FORMAT_FUNCTION(1, 2);

// Marks text as final presentation text: the key-taking helpers return it
// unchanged. The mark is kept by -copy but not by derived strings
// (appending, formatting), so wrap the final string.
NSString *_Nullable WQVerbatim(NSString *_Nullable text);
BOOL WQIsVerbatim(NSString *_Nullable text);

NS_ASSUME_NONNULL_END
