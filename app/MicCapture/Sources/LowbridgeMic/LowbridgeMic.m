#import "LowbridgeMic.h"

static NSError *LBMicError(NSString *reason) {
    return [NSError errorWithDomain:@"LowbridgeMic" code:1 userInfo:@{NSLocalizedDescriptionKey: reason}];
}

@implementation LBMicCapture

+ (BOOL)startEngine:(AVAudioEngine *)engine tap:(AVAudioNodeTapBlock)tap error:(NSError **)error {
    @try {
        AVAudioInputNode *input = engine.inputNode;
        AVAudioFormat *hardware = [input inputFormatForBus:0];
        if (hardware.sampleRate <= 0 || hardware.channelCount == 0) {
            if (error) *error = LBMicError(@"no microphone input is available");
            return NO;
        }
        // nil format: the node's own, so there is none here that could disagree with the hardware
        [input installTapOnBus:0 bufferSize:1024 format:nil block:tap];
        [engine prepare];
        return [engine startAndReturnError:error];
    } @catch (NSException *e) {
        NSLog(@"MIC_EXCEPTION %@: %@", e.name, e.reason);
        if (error) *error = LBMicError(e.reason ?: e.name);
        return NO;
    }
}

+ (void)stopEngine:(AVAudioEngine *)engine {
    @try {
        if (engine.isRunning) [engine stop];
        [engine.inputNode removeTapOnBus:0];
    } @catch (NSException *e) {
        NSLog(@"MIC_EXCEPTION on stop %@: %@", e.name, e.reason);
    }
}

@end
