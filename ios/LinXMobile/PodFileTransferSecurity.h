#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PodFileTransferSecurity : NSObject

+ (nullable NSURL *)scopedURLFromString:(NSString *)candidate
                         podRootString:(NSString *)podRoot
                                  error:(NSError **)error;

+ (nullable NSURL *)exactResponseURLFromString:(NSString *)candidate
                                  requestedURL:(NSURL *)requestedURL
                                 podRootString:(NSString *)podRoot
                                          error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
