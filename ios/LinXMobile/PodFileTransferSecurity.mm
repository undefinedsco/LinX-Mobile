#import "PodFileTransferSecurity.h"

static NSString *const PodFileTransferSecurityErrorDomain =
    @"co.undefineds.linx.PodFileTransfer.Security";

@implementation PodFileTransferSecurity

+ (nullable NSURL *)scopedURLFromString:(NSString *)candidate
                         podRootString:(NSString *)podRoot
                                  error:(NSError **)error
{
  NSRegularExpression *encodedTraversal =
      [NSRegularExpression regularExpressionWithPattern:
                               @"%(25)*((2e)|(2f)|(5c))"
                                                options:NSRegularExpressionCaseInsensitive
                                                  error:nil];
  if ([encodedTraversal firstMatchInString:candidate
                                    options:0
                                      range:NSMakeRange(0, candidate.length)] ||
      [encodedTraversal firstMatchInString:podRoot
                                    options:0
                                      range:NSMakeRange(0, podRoot.length)]) {
    [self setError:error message:@"Pod URL contains encoded traversal characters."];
    return nil;
  }

  NSURLComponents *targetComponents = [NSURLComponents componentsWithString:candidate];
  NSURLComponents *rootComponents = [NSURLComponents componentsWithString:podRoot];
  if (![self isValidHTTPComponents:targetComponents] ||
      ![self isValidHTTPComponents:rootComponents] ||
      rootComponents.percentEncodedQuery != nil) {
    [self setError:error message:@"Pod URL is invalid."];
    return nil;
  }

  NSString *targetScheme = targetComponents.scheme.lowercaseString;
  NSString *rootScheme = rootComponents.scheme.lowercaseString;
  NSString *targetHost = targetComponents.host.lowercaseString;
  NSString *rootHost = rootComponents.host.lowercaseString;
  if (![targetScheme isEqualToString:rootScheme] ||
      ![targetHost isEqualToString:rootHost] ||
      [self effectivePort:targetComponents] != [self effectivePort:rootComponents]) {
    [self setError:error message:@"Pod URL must have the same origin as the Pod root."];
    return nil;
  }

  NSString *targetPath = targetComponents.percentEncodedPath.length > 0
      ? targetComponents.percentEncodedPath
      : @"/";
  NSString *rootPath = rootComponents.percentEncodedPath.length > 0
      ? rootComponents.percentEncodedPath
      : @"/";
  NSString *decodedTargetPath =
      [targetPath stringByRemovingPercentEncoding];
  NSString *decodedRootPath =
      [rootPath stringByRemovingPercentEncoding];
  if (!decodedTargetPath || !decodedRootPath ||
      [decodedTargetPath containsString:@"\\"] ||
      [decodedRootPath containsString:@"\\"] ||
      [self containsDotSegment:decodedTargetPath] ||
      [self containsDotSegment:decodedRootPath]) {
    [self setError:error message:@"Pod URL contains an invalid path."];
    return nil;
  }

  NSString *rootContainer = [decodedRootPath hasSuffix:@"/"]
      ? decodedRootPath
      : [decodedRootPath stringByAppendingString:@"/"];
  NSString *rootWithoutSlash =
      [rootContainer substringToIndex:rootContainer.length - 1];
  if (![decodedTargetPath isEqualToString:decodedRootPath] &&
      ![decodedTargetPath isEqualToString:rootWithoutSlash] &&
      ![decodedTargetPath hasPrefix:rootContainer]) {
    [self setError:error message:@"Pod URL is outside the authenticated Pod root."];
    return nil;
  }

  NSURL *url = targetComponents.URL;
  if (!url) {
    [self setError:error message:@"Pod URL is invalid."];
  }
  return url;
}

+ (nullable NSURL *)exactResponseURLFromString:(NSString *)candidate
                                  requestedURL:(NSURL *)requestedURL
                                 podRootString:(NSString *)podRoot
                                          error:(NSError **)error
{
  NSURL *responseURL =
      [self scopedURLFromString:candidate
                 podRootString:podRoot
                          error:error];
  NSURLComponents *responseComponents =
      responseURL
          ? [NSURLComponents componentsWithURL:responseURL
                      resolvingAgainstBaseURL:NO]
          : nil;
  NSURLComponents *requestComponents =
      requestedURL
          ? [NSURLComponents componentsWithURL:requestedURL
                      resolvingAgainstBaseURL:NO]
          : nil;
  if (!responseURL ||
      ![self isValidHTTPComponents:requestComponents] ||
      ![responseComponents.scheme.lowercaseString
          isEqualToString:requestComponents.scheme.lowercaseString] ||
      ![responseComponents.host.lowercaseString
          isEqualToString:requestComponents.host.lowercaseString] ||
      [self effectivePort:responseComponents] !=
          [self effectivePort:requestComponents]) {
    if (responseURL) {
      [self setError:error
              message:@"Transfer response URL did not match the requested resource."];
    }
    return nil;
  }

  NSString *responsePath =
      responseComponents.percentEncodedPath.length > 0
          ? responseComponents.percentEncodedPath
          : @"/";
  NSString *requestPath =
      requestComponents.percentEncodedPath.length > 0
          ? requestComponents.percentEncodedPath
          : @"/";
  BOOL sameQuery =
      responseComponents.percentEncodedQuery ==
          requestComponents.percentEncodedQuery ||
      [responseComponents.percentEncodedQuery
          isEqualToString:requestComponents.percentEncodedQuery];
  if (![responsePath isEqualToString:requestPath] || !sameQuery) {
    [self setError:error
            message:@"Transfer response URL did not match the requested resource."];
    return nil;
  }
  return responseURL;
}

+ (BOOL)isValidHTTPComponents:(nullable NSURLComponents *)components
{
  if (!components) {
    return NO;
  }
  NSString *scheme = components.scheme.lowercaseString;
  return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) &&
      components.host.length > 0 &&
      components.user == nil &&
      components.password == nil &&
      components.fragment == nil;
}

+ (NSInteger)effectivePort:(NSURLComponents *)components
{
  if (components.port) {
    return components.port.integerValue;
  }
  return [components.scheme.lowercaseString isEqualToString:@"https"] ? 443 : 80;
}

+ (BOOL)containsDotSegment:(NSString *)path
{
  for (NSString *component in [path componentsSeparatedByString:@"/"]) {
    if ([component isEqualToString:@"."] || [component isEqualToString:@".."]) {
      return YES;
    }
  }
  return NO;
}

+ (void)setError:(NSError **)error message:(NSString *)message
{
  if (error) {
    *error =
        [NSError errorWithDomain:PodFileTransferSecurityErrorDomain
                            code:1
                        userInfo:@{NSLocalizedDescriptionKey : message}];
  }
}

@end
