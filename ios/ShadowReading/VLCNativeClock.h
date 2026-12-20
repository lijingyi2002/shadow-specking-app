#import <VLCKit/VLCKit.h>
#import <VLCKit/vlc/vlc.h>

@interface VLCMediaPlayer (SMRNativeClock)
- (void *)libVLCMediaPlayer;
@end

/// 原生 libvlc 时钟，单位毫秒；不可用时返回 -1。
int64_t SMRVLCNativeTimeMs(VLCMediaPlayer *player);
