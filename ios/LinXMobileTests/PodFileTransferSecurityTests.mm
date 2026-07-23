#import <XCTest/XCTest.h>

#import "../LinXMobile/PodFileTransferSecurity.h"

@interface PodFileTransferSecurityTests : XCTestCase
@end

@implementation PodFileTransferSecurityTests

- (void)testAcceptsSameOriginResourceUnderPodRoot
{
  NSError *error = nil;
  NSURL *url =
      [PodFileTransferSecurity
          scopedURLFromString:@"https://pod.example:443/alice/files/report.md"
                podRootString:@"https://pod.example/alice/"
                         error:&error];

  XCTAssertNotNil(url);
  XCTAssertNil(error);
}

- (void)testRejectsCrossOriginSiblingAndTraversalURLs
{
  NSArray<NSString *> *candidates = @[
    @"https://evil.example/alice/file.txt",
    @"https://pod.example/alice-other/file.txt",
    @"https://pod.example/alice/../secret.txt",
    @"https://pod.example/alice/a/../b.txt",
    @"https://pod.example/alice/%2e%2e/secret.txt",
    @"https://pod.example/alice/%252e%252e/secret.txt",
  ];

  for (NSString *candidate in candidates) {
    NSError *error = nil;
    NSURL *url =
        [PodFileTransferSecurity scopedURLFromString:candidate
                                      podRootString:@"https://pod.example/alice/"
                                               error:&error];
    XCTAssertNil(url, @"Expected %@ to be rejected", candidate);
    XCTAssertNotNil(error);
  }
}

- (void)testRejectsCredentialsFragmentsAndQueriedPodRoots
{
  NSArray<NSDictionary<NSString *, NSString *> *> *cases = @[
    @{
      @"candidate" : @"https://user:password@pod.example/alice/file.txt",
      @"root" : @"https://pod.example/alice/",
    },
    @{
      @"candidate" : @"https://@pod.example/alice/file.txt",
      @"root" : @"https://pod.example/alice/",
    },
    @{
      @"candidate" : @"https://pod.example/alice/file.txt#fragment",
      @"root" : @"https://pod.example/alice/",
    },
    @{
      @"candidate" : @"https://pod.example/alice/file.txt#",
      @"root" : @"https://pod.example/alice/",
    },
    @{
      @"candidate" : @"https://pod.example/alice/file.txt",
      @"root" : @"https://pod.example/alice/?scope=files",
    },
    @{
      @"candidate" : @"https://pod.example/alice/file.txt",
      @"root" : @"https://pod.example/alice/?",
    },
  ];

  for (NSDictionary<NSString *, NSString *> *testCase in cases) {
    NSError *error = nil;
    NSURL *url =
        [PodFileTransferSecurity scopedURLFromString:testCase[@"candidate"]
                                      podRootString:testCase[@"root"]
                                               error:&error];
    XCTAssertNil(url);
    XCTAssertNotNil(error);
  }
}

- (void)testExactResponseMustMatchRequestedPathAndQuery
{
  NSURL *requestedURL =
      [NSURL URLWithString:@"https://pod.example/alice/file.txt?version=1"];
  NSError *error = nil;
  NSURL *exact =
      [PodFileTransferSecurity
          exactResponseURLFromString:
              @"https://pod.example:443/alice/file.txt?version=1"
                       requestedURL:requestedURL
                      podRootString:@"https://pod.example/alice/"
                               error:&error];

  XCTAssertNotNil(exact);
  XCTAssertNil(error);

  NSArray<NSString *> *redirected = @[
    @"https://pod.example/alice/other.txt?version=1",
    @"https://pod.example/alice/file.txt?version=2",
    @"https://evil.example/alice/file.txt?version=1",
  ];
  for (NSString *candidate in redirected) {
    error = nil;
    NSURL *url =
        [PodFileTransferSecurity
            exactResponseURLFromString:candidate
                         requestedURL:requestedURL
                        podRootString:@"https://pod.example/alice/"
                                 error:&error];
    XCTAssertNil(url, @"Expected redirected response %@ to be rejected", candidate);
    XCTAssertNotNil(error);
  }

  error = nil;
  NSURL *encodedQueryRequest =
      [NSURL URLWithString:@"https://pod.example/alice/file.txt?name=a%26b"];
  NSURL *changedQuery =
      [PodFileTransferSecurity
          exactResponseURLFromString:
              @"https://pod.example/alice/file.txt?name=a&b"
                       requestedURL:encodedQueryRequest
                      podRootString:@"https://pod.example/alice/"
                               error:&error];
  XCTAssertNil(changedQuery);
  XCTAssertNotNil(error);
}

@end
