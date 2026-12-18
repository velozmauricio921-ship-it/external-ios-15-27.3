//
//  WQPatch.h
//  BAIJ STORE
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Prepare private patch storage.
void wq_prepare_patch_storage(void);

/// Import passwordless packages bundled in the IPA on the serial I/O queue.
void wq_install_preloaded_patches(void);

/// Main patch catalogue and Apply/Restore screen.
@interface WQPatchViewController : UITableViewController
- (instancetype)initWithSubcategory:(NSString *)subcategory;
@end

NS_ASSUME_NONNULL_END
