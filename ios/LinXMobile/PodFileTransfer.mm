#import "PodFileTransfer.h"

#import "PodFileTransferSecurity.h"

#import <React/RCTBridgeModule.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const PodFileTransferCacheDirectory =
    @"linx-pod-file-transfers";
static NSString *const PodFileTransferErrorValidation = @"E_VALIDATION";
static NSString *const PodFileTransferErrorDuplicateRequest =
    @"E_DUPLICATE_REQUEST";
static NSString *const PodFileTransferErrorCancelled = @"E_CANCELLED";
static NSString *const PodFileTransferErrorTimeout = @"E_TIMEOUT";
static NSString *const PodFileTransferErrorNetwork = @"E_NETWORK";
static NSString *const PodFileTransferErrorFile = @"E_FILE";

static NSString *PodFileTransferFNVHash(NSURL *fileURL, NSError **error)
{
  NSInputStream *stream = [NSInputStream inputStreamWithURL:fileURL];
  [stream open];
  uint32_t hash = 2166136261u;
  uint8_t buffer[64 * 1024];
  while (YES) {
    NSInteger count = [stream read:buffer maxLength:sizeof(buffer)];
    if (count < 0) {
      if (error) *error = stream.streamError;
      [stream close];
      return nil;
    }
    if (count == 0) break;
    for (NSInteger index = 0; index < count; index++) {
      hash ^= buffer[index];
      hash *= 16777619u;
    }
  }
  [stream close];
  static const char digits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
  char encoded[16] = {0};
  NSInteger cursor = 15;
  do {
    encoded[--cursor] = digits[hash % 36];
    hash /= 36;
  } while (hash > 0 && cursor > 0);
  NSString *value = [NSString stringWithUTF8String:&encoded[cursor]];
  while (value.length < 7) value = [@"0" stringByAppendingString:value];
  return [@"fnv1a-" stringByAppendingString:value];
}

@interface PodFileTransferContext : NSObject
@property(nonatomic, copy) NSString *requestId;
@property(nonatomic, strong) NSURLSessionTask *task;
@property(nonatomic, copy) RCTPromiseResolveBlock resolve;
@property(nonatomic, copy) RCTPromiseRejectBlock reject;
@property(nonatomic, strong, nullable) NSURL *destinationURL;
@property(nonatomic, strong, nullable) NSURL *uploadURL;
@property(nonatomic, strong) NSURL *requestedURL;
@property(nonatomic, copy) NSString *podRoot;
@property(nonatomic) BOOL accessedSecurityScopedResource;
@property(nonatomic) BOOL cancelled;
@property(nonatomic) int64_t bytesTransferred;
@property(nonatomic) NSTimeInterval lastProgressTimestamp;
@property(nonatomic, strong, nullable) NSError *fileError;
@end

@implementation PodFileTransferContext
@end

@interface PodFileTransfer ()
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, strong)
    NSMutableDictionary<NSNumber *, PodFileTransferContext *> *contextsByTask;
@property(nonatomic, strong)
    NSMutableDictionary<NSString *, PodFileTransferContext *> *contextsByRequest;
@end

@implementation PodFileTransfer

RCT_EXPORT_MODULE(PodFileTransfer)

- (instancetype)init
{
  self = [super init];
  if (self) {
    _contextsByTask = [NSMutableDictionary dictionary];
    _contextsByRequest = [NSMutableDictionary dictionary];

    NSURLSessionConfiguration *configuration =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.requestCachePolicy =
        NSURLRequestReloadIgnoringLocalCacheData;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPShouldSetCookies = NO;
    configuration.HTTPMaximumConnectionsPerHost = 4;
    configuration.timeoutIntervalForRequest = 60;
    configuration.timeoutIntervalForResource = 3600;

    NSOperationQueue *delegateQueue = [[NSOperationQueue alloc] init];
    delegateQueue.maxConcurrentOperationCount = 1;
    delegateQueue.qualityOfService = NSQualityOfServiceUtility;
    _session = [NSURLSession sessionWithConfiguration:configuration
                                             delegate:self
                                        delegateQueue:delegateQueue];
  }
  return self;
}

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (void)download:(JS::NativePodFileTransfer::DownloadRequest &)request
         resolve:(RCTPromiseResolveBlock)resolve
          reject:(RCTPromiseRejectBlock)reject
{
  NSString *requestId = request.requestId();
  NSError *validationError = nil;
  NSURL *url =
      [PodFileTransferSecurity scopedURLFromString:request.url()
                                    podRootString:request.podRoot()
                                             error:&validationError];
  if (!url ||
      ![self validateRequestId:requestId error:&validationError] ||
      ![self validateTimeout:request.timeoutMs() error:&validationError] ||
      ![self validateSuggestedFileName:request.suggestedFileName()
                                  error:&validationError]) {
    reject(PodFileTransferErrorValidation,
           validationError.localizedDescription ?: @"Transfer request is invalid.",
           validationError);
    return;
  }

  NSMutableURLRequest *urlRequest =
      [NSMutableURLRequest requestWithURL:url
                             cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                         timeoutInterval:request.timeoutMs() / 1000.0];
  urlRequest.HTTPMethod = @"GET";
  if (![self applyHeaders:request.headers()
            podRootString:request.podRoot()
                toRequest:urlRequest
                    error:&validationError]) {
    reject(PodFileTransferErrorValidation,
           validationError.localizedDescription,
           validationError);
    return;
  }

  NSURL *destinationURL =
      [self destinationURLForFileName:request.suggestedFileName()
                                error:&validationError];
  if (!destinationURL) {
    reject(PodFileTransferErrorFile,
           validationError.localizedDescription,
           validationError);
    return;
  }

  NSURLSessionDownloadTask *task =
      [self.session downloadTaskWithRequest:urlRequest];
  PodFileTransferContext *context = [[PodFileTransferContext alloc] init];
  context.requestId = requestId;
  context.task = task;
  context.resolve = resolve;
  context.reject = reject;
  context.destinationURL = destinationURL;
  context.requestedURL = url;
  context.podRoot = request.podRoot();
  if (![self registerContext:context]) {
    reject(PodFileTransferErrorDuplicateRequest,
           @"A transfer with this request ID is already active.",
           nil);
    return;
  }
  [task resume];
}

- (void)upload:(JS::NativePodFileTransfer::UploadRequest &)request
       resolve:(RCTPromiseResolveBlock)resolve
        reject:(RCTPromiseRejectBlock)reject
{
  NSString *requestId = request.requestId();
  NSError *validationError = nil;
  NSURL *url =
      [PodFileTransferSecurity scopedURLFromString:request.url()
                                    podRootString:request.podRoot()
                                             error:&validationError];
  NSURL *uploadURL = [NSURL URLWithString:request.localUri()];
  NSURLComponents *uploadComponents =
      uploadURL
          ? [NSURLComponents componentsWithURL:uploadURL
                      resolvingAgainstBaseURL:NO]
          : nil;
  if (!url ||
      ![self validateRequestId:requestId error:&validationError] ||
      ![self validateTimeout:request.timeoutMs() error:&validationError] ||
      !uploadURL ||
      !uploadURL.isFileURL ||
      uploadComponents.user != nil ||
      uploadComponents.password != nil ||
      uploadComponents.host.length > 0 ||
      uploadComponents.query != nil ||
      uploadComponents.fragment != nil ||
      !uploadURL.path.isAbsolutePath) {
    if (!validationError) {
      validationError =
          [self validationError:@"Upload URL must be a local file URL."];
    }
    reject(PodFileTransferErrorValidation,
           validationError.localizedDescription,
           validationError);
    return;
  }

  BOOL accessedSecurityScopedResource =
      [uploadURL startAccessingSecurityScopedResource];
  NSNumber *isRegularFile = nil;
  if (![uploadURL getResourceValue:&isRegularFile
                            forKey:NSURLIsRegularFileKey
                             error:&validationError] ||
      !isRegularFile.boolValue) {
    if (accessedSecurityScopedResource) {
      [uploadURL stopAccessingSecurityScopedResource];
    }
    reject(PodFileTransferErrorFile,
           @"Upload file is unavailable.",
           validationError);
    return;
  }

  NSMutableURLRequest *urlRequest =
      [NSMutableURLRequest requestWithURL:url
                             cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                         timeoutInterval:request.timeoutMs() / 1000.0];
  urlRequest.HTTPMethod = @"PUT";
  if (![self applyHeaders:request.headers()
            podRootString:request.podRoot()
                toRequest:urlRequest
                    error:&validationError]) {
    if (accessedSecurityScopedResource) {
      [uploadURL stopAccessingSecurityScopedResource];
    }
    reject(PodFileTransferErrorValidation,
           validationError.localizedDescription,
           validationError);
    return;
  }

  NSURLSessionUploadTask *task =
      [self.session uploadTaskWithRequest:urlRequest fromFile:uploadURL];
  PodFileTransferContext *context = [[PodFileTransferContext alloc] init];
  context.requestId = requestId;
  context.task = task;
  context.resolve = resolve;
  context.reject = reject;
  context.uploadURL = uploadURL;
  context.requestedURL = url;
  context.podRoot = request.podRoot();
  context.accessedSecurityScopedResource = accessedSecurityScopedResource;
  if (![self registerContext:context]) {
    if (accessedSecurityScopedResource) {
      [uploadURL stopAccessingSecurityScopedResource];
    }
    reject(PodFileTransferErrorDuplicateRequest,
           @"A transfer with this request ID is already active.",
           nil);
    return;
  }
  [task resume];
}

- (void)cancel:(NSString *)requestId
{
  PodFileTransferContext *context = nil;
  @synchronized(self) {
    context = self.contextsByRequest[requestId];
    context.cancelled = YES;
  }
  [context.task cancel];
}

- (void)removeTemporaryFile:(NSString *)localUri
                    resolve:(RCTPromiseResolveBlock)resolve
                     reject:(RCTPromiseRejectBlock)reject
{
  NSError *error = nil;
  NSURL *fileURL = [self managedFileURLFromString:localUri error:&error];
  if (!fileURL) {
    reject(PodFileTransferErrorValidation,
           error.localizedDescription,
           error);
    return;
  }
  if (![NSFileManager.defaultManager fileExistsAtPath:fileURL.path]) {
    resolve(@YES);
    return;
  }
  BOOL removed =
      [NSFileManager.defaultManager removeItemAtURL:fileURL error:&error];
  if (removed) {
    resolve(@YES);
  } else {
    reject(PodFileTransferErrorFile,
           @"Unable to remove temporary transfer file.",
           error);
  }
}

- (void)inspectTemporaryFile:(NSString *)localUri
                maxTextBytes:(double)maxTextBytes
                     resolve:(RCTPromiseResolveBlock)resolve
                      reject:(RCTPromiseRejectBlock)reject
{
  if (!isfinite(maxTextBytes) || maxTextBytes < 0 ||
      maxTextBytes > 10 * 1024 * 1024) {
    reject(PodFileTransferErrorValidation,
           @"Temporary file text limit is invalid.",
           nil);
    return;
  }
  NSError *error = nil;
  NSURL *fileURL = [self managedFileURLFromString:localUri error:&error];
  NSNumber *isRegularFile = nil;
  NSNumber *fileSize = nil;
  if (!fileURL ||
      ![fileURL getResourceValue:&isRegularFile
                          forKey:NSURLIsRegularFileKey
                           error:&error] ||
      !isRegularFile.boolValue ||
      ![fileURL getResourceValue:&fileSize
                          forKey:NSURLFileSizeKey
                           error:&error]) {
    reject(PodFileTransferErrorFile,
           @"Temporary source file is unavailable.",
           error);
    return;
  }
  NSString *sourceHash = PodFileTransferFNVHash(fileURL, &error);
  if (!sourceHash) {
    reject(PodFileTransferErrorFile,
           @"Unable to hash the temporary source file.",
           error);
    return;
  }
  NSMutableDictionary *result = [@{
    @"sourceHash" : sourceHash,
    @"byteCount" : fileSize,
  } mutableCopy];
  if (maxTextBytes > 0 && fileSize.doubleValue <= maxTextBytes) {
    NSData *data = [NSData dataWithContentsOfURL:fileURL
                                        options:NSDataReadingMappedIfSafe
                                          error:&error];
    NSString *text = data
        ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        : nil;
    if (!data || !text) {
      reject(PodFileTransferErrorFile,
             @"Temporary source text is not valid UTF-8.",
             error);
      return;
    }
    result[@"text"] = text;
  }
  resolve(result);
}

- (void)clearTemporaryFiles:(RCTPromiseResolveBlock)resolve
                     reject:(RCTPromiseRejectBlock)reject
{
  NSError *error = nil;
  NSURL *directoryURL = [self transferDirectoryURLWithError:&error];
  if (!directoryURL) {
    reject(PodFileTransferErrorFile,
           error.localizedDescription,
           error);
    return;
  }

  NSArray<NSURL *> *files =
      [NSFileManager.defaultManager contentsOfDirectoryAtURL:directoryURL
                                  includingPropertiesForKeys:nil
                                                     options:
                                                         NSDirectoryEnumerationSkipsHiddenFiles
                                                       error:&error];
  if (!files) {
    reject(PodFileTransferErrorFile,
           @"Unable to enumerate temporary transfer files.",
           error);
    return;
  }

  NSMutableSet<NSString *> *activePaths = [NSMutableSet set];
  @synchronized(self) {
    for (PodFileTransferContext *context in self.contextsByRequest.allValues) {
      if (context.destinationURL.path) {
        [activePaths
            addObject:context.destinationURL.URLByStandardizingPath.path];
      }
    }
  }
  NSUInteger removed = 0;
  for (NSURL *fileURL in files) {
    if (![activePaths containsObject:fileURL.URLByStandardizingPath.path] &&
        [NSFileManager.defaultManager removeItemAtURL:fileURL error:nil]) {
      removed += 1;
    }
  }
  resolve(@(removed));
}

- (void)enumerateDirectory:(NSString *)directoryUri
                   resolve:(RCTPromiseResolveBlock)resolve
                    reject:(RCTPromiseRejectBlock)reject
{
  NSURL *directoryURL = [NSURL URLWithString:directoryUri];
  NSURLComponents *components = directoryURL
      ? [NSURLComponents componentsWithURL:directoryURL resolvingAgainstBaseURL:NO]
      : nil;
  if (!directoryURL.isFileURL || components.host.length > 0 ||
      components.query != nil || components.fragment != nil) {
    reject(PodFileTransferErrorValidation,
           @"Directory import requires a local file directory URL.",
           nil);
    return;
  }

  NSError *error = nil;
  NSNumber *isDirectory = nil;
  if (![directoryURL getResourceValue:&isDirectory
                                forKey:NSURLIsDirectoryKey
                                 error:&error] ||
      !isDirectory.boolValue) {
    reject(PodFileTransferErrorFile,
           @"The selected directory is unavailable.",
           error);
    return;
  }

  BOOL accessed = [directoryURL startAccessingSecurityScopedResource];
  NSArray<NSURLResourceKey> *keys = @[
    NSURLIsDirectoryKey,
    NSURLIsRegularFileKey,
    NSURLIsSymbolicLinkKey,
    NSURLFileSizeKey,
    NSURLContentTypeKey,
  ];
  __block NSError *enumerationFailure = nil;
  NSDirectoryEnumerator<NSURL *> *enumerator =
      [NSFileManager.defaultManager
          enumeratorAtURL:directoryURL
          includingPropertiesForKeys:keys
          options:(NSDirectoryEnumerationSkipsHiddenFiles |
                   NSDirectoryEnumerationSkipsPackageDescendants)
          errorHandler:^BOOL(NSURL *url, NSError *enumerationError) {
            enumerationFailure = enumerationError;
            return NO;
          }];
  NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
  NSString *rootPath = directoryURL.path;
  NSString *rootName = directoryURL.lastPathComponent.length > 0
      ? directoryURL.lastPathComponent
      : @"Imported Folder";
  for (NSURL *url in enumerator) {
    NSDictionary<NSURLResourceKey, id> *values =
        [url resourceValuesForKeys:keys error:&error];
    if (!values) break;
    if ([values[NSURLIsSymbolicLinkKey] boolValue]) {
      [enumerator skipDescendants];
      continue;
    }
    if (![values[NSURLIsRegularFileKey] boolValue]) continue;
    NSString *relative = [url.path substringFromIndex:rootPath.length];
    while ([relative hasPrefix:@"/"]) relative = [relative substringFromIndex:1];
    if (relative.length == 0) continue;
    NSString *relativePath = [NSString stringWithFormat:@"%@/%@", rootName, relative];
    NSMutableDictionary *entry = [@{
      @"localUri" : url.absoluteString,
      @"relativePath" : relativePath,
      @"name" : url.lastPathComponent,
    } mutableCopy];
    NSNumber *size = values[NSURLFileSizeKey];
    if (size) entry[@"byteCount"] = size;
    UTType *contentType = values[NSURLContentTypeKey];
    if (contentType.preferredMIMEType) entry[@"mimeType"] = contentType.preferredMIMEType;
    [entries addObject:entry];
    if (entries.count > 10000) {
      error = [NSError errorWithDomain:PodFileTransferErrorFile
                                  code:1
                              userInfo:@{NSLocalizedDescriptionKey : @"The selected directory contains more than 10,000 files."}];
      break;
    }
  }
  if (!error) error = enumerationFailure;
  if (accessed) [directoryURL stopAccessingSecurityScopedResource];
  if (error) {
    reject(PodFileTransferErrorFile,
           @"Unable to enumerate the selected directory.",
           error);
    return;
  }
  resolve(entries);
}

- (void)invalidate
{
  NSArray<PodFileTransferContext *> *contexts = nil;
  @synchronized(self) {
    contexts = self.contextsByTask.allValues;
    [self.contextsByTask removeAllObjects];
    [self.contextsByRequest removeAllObjects];
  }
  for (PodFileTransferContext *context in contexts) {
    context.cancelled = YES;
    [context.task cancel];
    [self stopAccessingUploadURLForContext:context];
    context.reject(PodFileTransferErrorCancelled,
                   @"Transfer was cancelled.",
                   nil);
  }
  [self.session invalidateAndCancel];
}

- (void)URLSession:(NSURLSession *)session
                    task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:
                 (void (^)(NSURLRequest *_Nullable))completionHandler
{
  // Authenticated requests must never follow a redirect. The original 3xx
  // response is returned to JavaScript so the repository can surface it.
  completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session
              downloadTask:(NSURLSessionDownloadTask *)downloadTask
              didWriteData:(int64_t)bytesWritten
         totalBytesWritten:(int64_t)totalBytesWritten
 totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite
{
  PodFileTransferContext *context =
      [self contextForTask:downloadTask];
  if (!context) {
    return;
  }
  context.bytesTransferred = totalBytesWritten;
  [self emitProgressForContext:context
                         total:totalBytesExpectedToWrite];
}

- (void)URLSession:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
      didSendBodyData:(int64_t)bytesSent
       totalBytesSent:(int64_t)totalBytesSent
totalBytesExpectedToSend:(int64_t)totalBytesExpectedToSend
{
  PodFileTransferContext *context = [self contextForTask:task];
  if (!context) {
    return;
  }
  context.bytesTransferred = totalBytesSent;
  [self emitProgressForContext:context
                         total:totalBytesExpectedToSend];
}

- (void)URLSession:(NSURLSession *)session
          downloadTask:(NSURLSessionDownloadTask *)downloadTask
  didFinishDownloadingToURL:(NSURL *)location
{
  PodFileTransferContext *context =
      [self contextForTask:downloadTask];
  NSHTTPURLResponse *response =
      (NSHTTPURLResponse *)downloadTask.response;
  if (!context ||
      context.cancelled ||
      ![response isKindOfClass:NSHTTPURLResponse.class] ||
      response.statusCode < 200 ||
      response.statusCode >= 300) {
    return;
  }

  NSError *error = nil;
  [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                          error:nil];
  if (![NSFileManager.defaultManager moveItemAtURL:location
                                             toURL:context.destinationURL
                                             error:&error]) {
    context.fileError = error;
    return;
  }
  [self protectFileAtURL:context.destinationURL error:&error];
  if (error) {
    [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                            error:nil];
    context.fileError = error;
  }
}

- (void)URLSession:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
didCompleteWithError:(nullable NSError *)error
{
  PodFileTransferContext *context = [self removeContextForTask:task];
  if (!context) {
    return;
  }
  [self stopAccessingUploadURLForContext:context];

  if (context.cancelled ||
      (error &&
       [error.domain isEqualToString:NSURLErrorDomain] &&
       error.code == NSURLErrorCancelled)) {
    [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                            error:nil];
    context.reject(PodFileTransferErrorCancelled,
                   @"Transfer was cancelled.",
                   nil);
    return;
  }
  if (context.fileError) {
    context.reject(PodFileTransferErrorFile,
                   @"Unable to store the downloaded file.",
                   context.fileError);
    return;
  }
  if (error) {
    [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                            error:nil];
    BOOL timedOut =
        [error.domain isEqualToString:NSURLErrorDomain] &&
        error.code == NSURLErrorTimedOut;
    context.reject(timedOut ? PodFileTransferErrorTimeout
                            : PodFileTransferErrorNetwork,
                   timedOut ? @"File transfer timed out."
                            : @"File transfer failed.",
                   error);
    return;
  }

  NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
  if (![response isKindOfClass:NSHTTPURLResponse.class] || !response.URL) {
    [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                            error:nil];
    context.reject(PodFileTransferErrorNetwork,
                   @"File transfer returned an invalid response.",
                   nil);
    return;
  }

  NSError *scopeError = nil;
  // The delegate rejects redirects. Re-validating the final URL protects
  // against future session configuration regressions.
  NSURL *finalURL =
      [PodFileTransferSecurity
          exactResponseURLFromString:response.URL.absoluteString
                       requestedURL:context.requestedURL
                      podRootString:context.podRoot
                               error:&scopeError];
  if (!finalURL) {
    [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                            error:nil];
    context.reject(PodFileTransferErrorValidation,
                   @"Transfer response URL was outside the requested resource.",
                   scopeError);
    return;
  }

  BOOL succeeded = response.statusCode >= 200 && response.statusCode < 300;
  if (!succeeded) {
    [NSFileManager.defaultManager removeItemAtURL:context.destinationURL
                                            error:nil];
  }
  NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:@{
    @"status" : @(response.statusCode),
    @"headers" : [self responseHeaders:response],
    @"finalUrl" : finalURL.absoluteString,
    @"bytesTransferred" : @(context.bytesTransferred),
  }];
  if (succeeded && context.destinationURL) {
    result[@"localUri"] = context.destinationURL.absoluteString;
  }
  context.resolve(result);
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativePodFileTransferSpecJSI>(
      params);
}

- (BOOL)registerContext:(PodFileTransferContext *)context
{
  @synchronized(self) {
    if (self.contextsByRequest[context.requestId]) {
      return NO;
    }
    self.contextsByRequest[context.requestId] = context;
    self.contextsByTask[@(context.task.taskIdentifier)] = context;
    return YES;
  }
}

- (nullable PodFileTransferContext *)contextForTask:(NSURLSessionTask *)task
{
  @synchronized(self) {
    return self.contextsByTask[@(task.taskIdentifier)];
  }
}

- (nullable PodFileTransferContext *)removeContextForTask:
    (NSURLSessionTask *)task
{
  @synchronized(self) {
    PodFileTransferContext *context =
        self.contextsByTask[@(task.taskIdentifier)];
    if (context) {
      [self.contextsByTask removeObjectForKey:@(task.taskIdentifier)];
      [self.contextsByRequest removeObjectForKey:context.requestId];
    }
    return context;
  }
}

- (void)emitProgressForContext:(PodFileTransferContext *)context
                         total:(int64_t)total
{
  NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
  BOOL isFinal = total >= 0 && context.bytesTransferred >= total;
  if (!isFinal &&
      context.lastProgressTimestamp > 0 &&
      now - context.lastProgressTimestamp < 0.1) {
    return;
  }
  context.lastProgressTimestamp = now;
  [self emitOnTransferProgress:@{
    @"requestId" : context.requestId,
    @"bytesTransferred" : @(context.bytesTransferred),
    @"totalBytes" : @(total),
  }];
}

- (void)stopAccessingUploadURLForContext:
    (PodFileTransferContext *)context
{
  if (context.accessedSecurityScopedResource && context.uploadURL) {
    [context.uploadURL stopAccessingSecurityScopedResource];
    context.accessedSecurityScopedResource = NO;
  }
}

- (BOOL)validateRequestId:(NSString *)requestId
                    error:(NSError **)error
{
  NSRegularExpression *pattern =
      [NSRegularExpression regularExpressionWithPattern:
                               @"^[A-Za-z0-9._-]{1,128}$"
                                                options:0
                                                  error:nil];
  BOOL valid =
      [pattern firstMatchInString:requestId
                          options:0
                            range:NSMakeRange(0, requestId.length)] != nil;
  if (!valid && error) {
    *error = [self validationError:@"Transfer request ID is invalid."];
  }
  return valid;
}

- (BOOL)validateTimeout:(double)timeoutMs
                  error:(NSError **)error
{
  BOOL valid =
      isfinite(timeoutMs) && timeoutMs >= 1000 && timeoutMs <= 3600000;
  if (!valid && error) {
    *error =
        [self validationError:
                  @"Transfer timeout must be between 1 second and 1 hour."];
  }
  return valid;
}

- (BOOL)validateSuggestedFileName:(NSString *)fileName
                            error:(NSError **)error
{
  BOOL valid =
      fileName.length > 0 &&
      ![fileName isEqualToString:@"."] &&
      ![fileName isEqualToString:@".."] &&
      [fileName rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                                        @"/\\\0"]]
              .location == NSNotFound;
  if (!valid && error) {
    *error = [self validationError:@"Suggested file name is invalid."];
  }
  return valid;
}

- (BOOL)applyHeaders:
            (facebook::react::LazyVector<
                JS::NativePodFileTransfer::TransferHeader>)headers
         podRootString:(NSString *)podRoot
             toRequest:(NSMutableURLRequest *)request
                 error:(NSError **)error
{
  NSRegularExpression *namePattern =
      [NSRegularExpression regularExpressionWithPattern:
                               @"^[!#$%&'*+\\-.^_`|~0-9A-Za-z]+$"
                                                options:0
                                                  error:nil];
  NSSet<NSString *> *managedHeaders =
      [NSSet setWithArray:@[
        @"host",
        @"content-length",
        @"transfer-encoding",
        @"connection",
      ]];
  for (const auto &header : headers) {
    NSString *name = header.name();
    NSString *value = header.value();
    BOOL validName =
        [namePattern firstMatchInString:name
                                options:0
                                  range:NSMakeRange(0, name.length)] != nil;
    if (!validName ||
        [value rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet]
                .location != NSNotFound ||
        [managedHeaders containsObject:name.lowercaseString]) {
      if (error) {
        *error = [self validationError:@"HTTP header is invalid."];
      }
      return NO;
    }
    if ([name caseInsensitiveCompare:@"Destination"] == NSOrderedSame &&
        ![PodFileTransferSecurity scopedURLFromString:value
                                       podRootString:podRoot
                                                error:error]) {
      return NO;
    }
    [request setValue:value forHTTPHeaderField:name];
  }
  return YES;
}

- (nullable NSURL *)transferDirectoryURLWithError:(NSError **)error
{
  NSURL *cacheURL =
      [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                          inDomains:NSUserDomainMask]
          .firstObject;
  NSURL *directoryURL =
      [cacheURL URLByAppendingPathComponent:PodFileTransferCacheDirectory
                               isDirectory:YES];
  NSDictionary *attributes = @{
    NSFileProtectionKey :
        NSFileProtectionCompleteUntilFirstUserAuthentication,
  };
  if (![NSFileManager.defaultManager
          createDirectoryAtURL:directoryURL
   withIntermediateDirectories:YES
                    attributes:attributes
                         error:error]) {
    return nil;
  }
  [directoryURL setResourceValue:@YES
                          forKey:NSURLIsExcludedFromBackupKey
                           error:nil];
  return directoryURL;
}

- (nullable NSURL *)destinationURLForFileName:(NSString *)fileName
                                        error:(NSError **)error
{
  NSURL *directoryURL = [self transferDirectoryURLWithError:error];
  if (!directoryURL) {
    return nil;
  }
  NSString *uniqueName =
      [NSString stringWithFormat:@"%@-%@", NSUUID.UUID.UUIDString, fileName];
  return [directoryURL URLByAppendingPathComponent:uniqueName
                                       isDirectory:NO];
}

- (void)protectFileAtURL:(NSURL *)fileURL error:(NSError **)error
{
  [NSFileManager.defaultManager
      setAttributes:@{
        NSFileProtectionKey :
            NSFileProtectionCompleteUntilFirstUserAuthentication,
      }
       ofItemAtPath:fileURL.path
              error:error];
  if (!error || !*error) {
    [fileURL setResourceValue:@YES
                       forKey:NSURLIsExcludedFromBackupKey
                        error:error];
  }
}

- (nullable NSURL *)managedFileURLFromString:(NSString *)localUri
                                       error:(NSError **)error
{
  NSURL *fileURL =
      [NSURL URLWithString:localUri].URLByStandardizingPath.URLByResolvingSymlinksInPath;
  NSURL *directoryURL =
      [self transferDirectoryURLWithError:error]
          .URLByStandardizingPath.URLByResolvingSymlinksInPath;
  if (!fileURL.isFileURL ||
      !directoryURL ||
      ![fileURL.path
          hasPrefix:[directoryURL.path stringByAppendingString:@"/"]]) {
    if (error && !*error) {
      *error =
          [self validationError:
                    @"File is outside the managed transfer cache."];
    }
    return nil;
  }
  return fileURL;
}

- (NSArray<NSDictionary *> *)responseHeaders:
    (NSHTTPURLResponse *)response
{
  NSMutableArray<NSDictionary *> *headers = [NSMutableArray array];
  [response.allHeaderFields
      enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        [headers addObject:@{
          @"name" : [key description],
          @"value" : [value description],
        }];
      }];
  return headers;
}

- (NSError *)validationError:(NSString *)message
{
  return [NSError errorWithDomain:@"co.undefineds.linx.PodFileTransfer"
                             code:1
                         userInfo:@{NSLocalizedDescriptionKey : message}];
}

@end
