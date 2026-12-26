import Foundation

@main
struct PlaybackInteractionPolicyTests {
    static func main() {
        startWatchdog()

        testRangeServerResumePolicy()
        testEnglishToggleClosesChinese()
        testChineseToggleOnlyChangesChinese()
        testToggleBothKeepsExistingBehavior()
        testTranscriptWidthClamp()

        finish("PlaybackInteractionPolicy")
    }

    private static func testRangeServerResumePolicy() {
        check(
            !PlaybackRangeResumePolicy.shouldResetRangeServer(hasActivePlayback: true),
            "活跃播放器回前台时必须保留现有 Range server"
        )
        check(
            PlaybackRangeResumePolicy.shouldResetRangeServer(hasActivePlayback: false),
            "空闲状态回前台时应重建 Range server"
        )
    }

    private static func testEnglishToggleClosesChinese() {
        let bothOn = SubtitleVisibilityPolicy.togglingEnglish(
            SubtitleVisibilityState(english: true, chinese: true)
        )
        check(!bothOn.english, "英中同时开启时关闭英文应关闭英文")
        check(!bothOn.chinese, "关闭英文时应联动关闭已开启的中文")

        let englishOnly = SubtitleVisibilityPolicy.togglingEnglish(
            SubtitleVisibilityState(english: true, chinese: false)
        )
        check(!englishOnly.english, "仅英文开启时关闭英文应关闭英文")
        check(!englishOnly.chinese, "仅英文开启时关闭英文后中文仍应关闭")

        let reopenWithChinese = SubtitleVisibilityPolicy.togglingEnglish(
            SubtitleVisibilityState(english: false, chinese: true)
        )
        check(reopenWithChinese.english, "关闭状态下切英文应重新显示英文")
        check(reopenWithChinese.chinese, "重新打开英文不应改变当前中文状态")

        let reopenWithoutChinese = SubtitleVisibilityPolicy.togglingEnglish(
            SubtitleVisibilityState(english: false, chinese: false)
        )
        check(reopenWithoutChinese.english, "关闭状态下切英文应重新显示英文")
        check(!reopenWithoutChinese.chinese, "重新打开英文不应自行开启中文")
    }

    private static func testChineseToggleOnlyChangesChinese() {
        let englishOnChineseOff = SubtitleVisibilityPolicy.togglingChinese(
            SubtitleVisibilityState(english: true, chinese: false)
        )
        check(englishOnChineseOff.english, "开启中文不应改变英文开启状态")
        check(englishOnChineseOff.chinese, "开启中文应显示中文")

        let englishOnChineseOn = SubtitleVisibilityPolicy.togglingChinese(
            SubtitleVisibilityState(english: true, chinese: true)
        )
        check(englishOnChineseOn.english, "关闭中文不应改变英文开启状态")
        check(!englishOnChineseOn.chinese, "关闭中文应隐藏中文")

        let englishOffChineseOff = SubtitleVisibilityPolicy.togglingChinese(
            SubtitleVisibilityState(english: false, chinese: false)
        )
        check(!englishOffChineseOff.english, "开启中文不应自动打开英文")
        check(englishOffChineseOff.chinese, "英文关闭时仍可单独开启中文")

        let englishOffChineseOn = SubtitleVisibilityPolicy.togglingChinese(
            SubtitleVisibilityState(english: false, chinese: true)
        )
        check(!englishOffChineseOn.english, "关闭中文不应打开英文")
        check(!englishOffChineseOn.chinese, "英文关闭时中文开关也应只关闭中文")
    }

    private static func testToggleBothKeepsExistingBehavior() {
        for state in [
            SubtitleVisibilityState(english: true, chinese: true),
            SubtitleVisibilityState(english: true, chinese: false),
            SubtitleVisibilityState(english: false, chinese: true),
        ] {
            let next = SubtitleVisibilityPolicy.togglingBoth(state)
            check(!next.english && !next.chinese, "任一字幕开启时 toggleBoth 应全部关闭：\(state)")
        }

        let bothOff = SubtitleVisibilityPolicy.togglingBoth(
            SubtitleVisibilityState(english: false, chinese: false)
        )
        check(bothOff.english && bothOff.chinese, "两者全关时 toggleBoth 应全部开启")
    }

    private static func testTranscriptWidthClamp() {
        check(
            TranscriptLayoutPolicy.clamp(200) == 240,
            "台本宽度小于 240pt 时应钳制到 240pt"
        )
        check(
            TranscriptLayoutPolicy.clamp(240) == 240,
            "台本宽度 240pt 应保持不变"
        )
        check(
            TranscriptLayoutPolicy.clamp(420) == 420,
            "范围内的台本宽度应保持不变"
        )
        check(
            TranscriptLayoutPolicy.clamp(500) == 500,
            "台本宽度 500pt 应保持不变"
        )
        check(
            TranscriptLayoutPolicy.clamp(760) == 500,
            "台本宽度大于 500pt 时应钳制到 500pt"
        )
        check(
            TranscriptLayoutPolicy.clamp(.nan) == TranscriptLayoutPolicy.defaultWidth,
            "非法台本宽度应回退到默认值"
        )
    }
}
