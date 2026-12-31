/**
 * Copyright (c) 2015-present, Facebook, Inc.
 * All rights reserved.
 *
 * This source code is licensed under the BSD-style license found in the
 * LICENSE file in the root directory of this source tree.
 */

#import "FBScreenshotCommands.h"

#import "XCUIDevice+FBHelpers.h"
#import "FBRouteRequest.h"
#import "FBSession.h"
#import "XCUIApplication.h"
#import "XCUIApplication+FBHelpers.h"

@import UIKit;
@import Vision;

@implementation FBScreenshotCommands

#pragma mark - <FBCommandHandler>

+ (NSArray *)routes
{
  return
  @[
    [[FBRoute GET:@"/screenshot"].withoutSession.standalone respondWithTarget:self action:@selector(handleGetScreenshot:)],
    [[FBRoute GET:@"/screenshot"].standalone respondWithTarget:self action:@selector(handleGetScreenshot:)],
    // Текст экрана, распознанный на самом iPhone (Apple Vision): снимок никуда не передаётся
    [[FBRoute GET:@"/wda/ocr"].withoutSession.standalone respondWithTarget:self action:@selector(handleGetTexts:)],
    [[FBRoute POST:@"/wda/ocr"].withoutSession.standalone respondWithTarget:self action:@selector(handleGetTexts:)],
  ];
}


#pragma mark - Commands

+ (id<FBResponsePayload>)handleGetScreenshot:(FBRouteRequest *)request
{
  NSError *error;
  NSData *screenshotData = [[XCUIDevice sharedDevice] fb_screenshotWithError:&error];
  if (nil == screenshotData) {
    return FBResponseWithStatus([FBCommandStatus unableToCaptureScreenErrorWithMessage:error.description traceback:nil]);
  }
  NSString *screenshot = [screenshotData base64EncodedStringWithOptions:(NSDataBase64EncodingOptions)0];
  return FBResponseWithObject(screenshot);
}

/**
 Text on screen recognized on the device with Vision.
 Optional body: {"orientation": "up|down|left|right" (default: from the active app),
                 "level": "accurate|fast" (default accurate), "languages": ["ru-RU", "en-US"]}.
 Answer: {"width", "height" of the upright picture, "orientation", "texts": [{"text", "score", "x", "y", "w", "h"}]},
 boxes normalized to 0..1, origin at the top left of the upright picture.
 */
+ (id<FBResponsePayload>)handleGetTexts:(FBRouteRequest *)request
{
  NSError *error;
  NSData *screenshotData = [[XCUIDevice sharedDevice] fb_screenshotWithError:&error];
  if (nil == screenshotData) {
    return FBResponseWithStatus([FBCommandStatus unableToCaptureScreenErrorWithMessage:error.description traceback:nil]);
  }
  UIImage *picture = [UIImage imageWithData:screenshotData];
  CGImageRef image = picture.CGImage;
  if (NULL == image) {
    return FBResponseWithStatus([FBCommandStatus unableToCaptureScreenErrorWithMessage:@"Cannot decode the screenshot" traceback:nil]);
  }
  size_t rawWidth = CGImageGetWidth(image);
  size_t rawHeight = CGImageGetHeight(image);

  NSString *orientation = request.arguments[@"orientation"];
  if (![orientation isKindOfClass:NSString.class]) {
    orientation = @"up";
    if (rawHeight > rawWidth) {
      XCUIApplication *application = request.session.activeApplication ?: XCUIApplication.fb_activeApplication;
      switch (application.interfaceOrientation) {
        case UIInterfaceOrientationLandscapeRight: orientation = @"left"; break;
        case UIInterfaceOrientationLandscapeLeft: orientation = @"right"; break;
        case UIInterfaceOrientationPortraitUpsideDown: orientation = @"down"; break;
        default: break;
      }
    }
  }
  CGImagePropertyOrientation cgOrientation = kCGImagePropertyOrientationUp;
  if ([orientation isEqualToString:@"left"]) {
    cgOrientation = kCGImagePropertyOrientationLeft;
  } else if ([orientation isEqualToString:@"right"]) {
    cgOrientation = kCGImagePropertyOrientationRight;
  } else if ([orientation isEqualToString:@"down"]) {
    cgOrientation = kCGImagePropertyOrientationDown;
  }
  BOOL turned = cgOrientation == kCGImagePropertyOrientationLeft || cgOrientation == kCGImagePropertyOrientationRight;

  VNRecognizeTextRequest *recognize = [[VNRecognizeTextRequest alloc] init];
  recognize.recognitionLevel = [request.arguments[@"level"] isEqual:@"fast"]
    ? VNRequestTextRecognitionLevelFast : VNRequestTextRecognitionLevelAccurate;
  recognize.usesLanguageCorrection = NO;
  NSArray *languages = request.arguments[@"languages"];
  recognize.recognitionLanguages = [languages isKindOfClass:NSArray.class] && languages.count > 0
    ? languages : @[@"ru-RU", @"en-US"];

  VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image
                                                                      orientation:cgOrientation
                                                                          options:@{}];
  if (![handler performRequests:@[recognize] error:&error]) {
    return FBResponseWithUnknownError(error);
  }
  NSMutableArray *texts = [NSMutableArray array];
  for (VNRecognizedTextObservation *observation in recognize.results ?: @[]) {
    VNRecognizedText *best = [observation topCandidates:1].firstObject;
    if (nil == best) {
      continue;
    }
    CGRect box = observation.boundingBox;   // normalized, origin at the bottom left
    [texts addObject:@{
      @"text": best.string,
      @"score": @(best.confidence),
      @"x": @(box.origin.x),
      @"y": @(1.0 - box.origin.y - box.size.height),
      @"w": @(box.size.width),
      @"h": @(box.size.height),
    }];
  }
  return FBResponseWithObject(@{
    @"width": @(turned ? rawHeight : rawWidth),
    @"height": @(turned ? rawWidth : rawHeight),
    @"orientation": orientation,
    @"texts": texts,
  });
}

@end
