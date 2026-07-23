#import <LinXMobileSpec/LinXMobileSpec.h>
#import <React/RCTInvalidating.h>

NS_ASSUME_NONNULL_BEGIN

@interface PodFileTransfer : NativePodFileTransferSpecBase <
                                 NativePodFileTransferSpec,
                                 RCTInvalidating,
                                 NSURLSessionDownloadDelegate,
                                 NSURLSessionTaskDelegate>
@end

NS_ASSUME_NONNULL_END
