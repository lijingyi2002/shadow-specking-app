#import "VLCNativeClock.h"

int64_t SMRVLCNativeTimeMs(VLCMediaPlayer *player) {
    if (player == nil) {
        return -1;
    }
    void *native = [player libVLCMediaPlayer];
    if (native == NULL) {
        return -1;
    }
    libvlc_time_t time = libvlc_media_player_get_time((libvlc_media_player_t *)native);
    if (time < 0) {
        return -1;
    }
    // libvlc 4 的时间单位是微秒。
    return (int64_t)(time / 1000);
}
