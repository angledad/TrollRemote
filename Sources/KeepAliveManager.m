#import "KeepAliveManager.h"
#import <AVFoundation/AVFoundation.h>

@interface KeepAliveManager ()
@property (nonatomic, strong, nullable) AVAudioPlayer *player;
@property (nonatomic, readwrite) BOOL isActive;
@end

@implementation KeepAliveManager

+ (instancetype)shared {
    static KeepAliveManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[KeepAliveManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleAudioInterruption:)
                                                     name:AVAudioSessionInterruptionNotification
                                                   object:nil];
    }
    return self;
}

- (void)handleAudioInterruption:(NSNotification *)note {
    if (!self.isActive) return;
    NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeEnded) {
        AVAudioSession *session = [AVAudioSession sharedInstance];
        [session setCategory:AVAudioSessionCategoryPlayback
                 withOptions:AVAudioSessionCategoryOptionMixWithOthers
                       error:nil];
        [session setActive:YES error:nil];
        [self.player play];
    }
}

- (void)start {
    if (self.isActive) return;
    NSError *err = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:&err];
    [session setActive:YES error:&err];

    NSData *wav = [self makeSilentWavWithDuration:2.0 sampleRate:8000];
    AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithData:wav error:&err];
    if (!p || err) return;
    p.numberOfLoops = -1;
    p.volume = 0.0f;
    [p prepareToPlay];
    [p play];

    self.player = p;
    self.isActive = YES;
}

- (void)stop {
    [self.player stop];
    self.player = nil;
    self.isActive = NO;
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:nil];
}

- (NSData *)makeSilentWavWithDuration:(double)durationSec sampleRate:(uint32_t)sampleRate {
    uint16_t numChannels = 1;
    uint16_t bitsPerSample = 16;
    uint32_t numSamples = (uint32_t)(durationSec * (double)sampleRate);
    uint32_t dataSize = numSamples * numChannels * (bitsPerSample / 8);
    uint32_t chunkSize = 36 + dataSize;
    uint32_t subchunk1Size = 16;
    uint16_t audioFormat = 1;
    uint32_t byteRate = sampleRate * numChannels * (bitsPerSample / 8);
    uint16_t blockAlign = numChannels * (bitsPerSample / 8);

    NSMutableData *data = [NSMutableData dataWithCapacity:44 + dataSize];
    [data appendBytes:"RIFF" length:4];
    [data appendBytes:&chunkSize length:4];
    [data appendBytes:"WAVE" length:4];
    [data appendBytes:"fmt " length:4];
    [data appendBytes:&subchunk1Size length:4];
    [data appendBytes:&audioFormat length:2];
    [data appendBytes:&numChannels length:2];
    [data appendBytes:&sampleRate length:4];
    [data appendBytes:&byteRate length:4];
    [data appendBytes:&blockAlign length:2];
    [data appendBytes:&bitsPerSample length:2];
    [data appendBytes:"data" length:4];
    [data appendBytes:&dataSize length:4];
    [data increaseLengthBy:dataSize];
    return data;
}

@end
