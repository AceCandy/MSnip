/// 只凭画面分不清「页面滚了」和「页面自己变了」：开始截图后加载出的广告、闲置时收到的新消息
/// 都会把正文推走。会话按用户最近一次操作判断，闲置时的变化不参与定位，也不写进长图。
public enum ScrollInputActivity {
    /// 平滑滚动、触控板惯性和多数网页的滚动动画都在这段时间内结束，惯性期间系统还会持续发出滚轮事件
    public static let window: Double = 1.0
    /// 开始截图时用户刚按过快捷键或点过按钮，最近一次输入应在这个范围内；否则视为拿不到输入时间
    public static let startupEvidence: Double = 60

    /// 开始截图那一刻是否能读到可信的输入时间。读不到时本次会话不启用闲置判断，行为与以前相同。
    public static func clockAvailable(secondsSinceInputAtStart s: Double) -> Bool {
        s.isFinite && s >= 0 && s < startupEvidence
    }

    /// - Parameters:
    ///   - secondsSinceInput: 最近一次滚轮、按键、鼠标按下或拖动距今的秒数
    ///   - secondsSinceStart: 开始取景距今的秒数；开始截图那次点击或快捷键不算操作
    public static func isActive(secondsSinceInput: Double, secondsSinceStart: Double, autoScrolling: Bool) -> Bool {
        if autoScrolling { return true }
        guard secondsSinceInput.isFinite, secondsSinceInput >= 0 else { return true }
        return secondsSinceInput < secondsSinceStart && secondsSinceInput <= window
    }
}
