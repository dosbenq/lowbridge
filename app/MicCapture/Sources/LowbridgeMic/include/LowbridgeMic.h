#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Microphone capture on an AVAudioEngine. Every failure comes back as an NSError, including the Objective-C exceptions
/// AVFAudio raises (`installTapOnBus:` with an input it cannot record from).
@interface LBMicCapture : NSObject

/// Taps the input node and starts `engine`. Activate a recording audio session first and pass a new engine: an input node
/// made under another audio session keeps that session's format.
+ (BOOL)startEngine:(AVAudioEngine *)engine tap:(AVAudioNodeTapBlock)tap error:(NSError *_Nullable *_Nullable)error;

/// Removes the tap and stops `engine`. Never fails.
+ (void)stopEngine:(AVAudioEngine *)engine;

@end

NS_ASSUME_NONNULL_END
