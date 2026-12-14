//
//  WQPatch.h
//  WQ Files
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Prepare private patch storage.
void wq_prepare_patch_storage(void);

/// Main patch catalogue and Apply/Restore screen.
@interface WQPatchViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END
