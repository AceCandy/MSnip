import AppKit
import Darwin
import Foundation
import MSnipCore

// 离线 Vision 独立子进程模式：不触发单实例检查、不初始化 AppKit/Dock，闲置自动退出以 100% 释放神经网络内存
if CommandLine.arguments.contains("--vision-worker") {
    VisionWorkerProcess.runMainLoop()
}

#if DEBUG
// 调试用离屏渲染设置页（不触发单实例转发、不挂载日志与热键）
if MainActor.assumeIsolated({ DebugSettingsSnapshot.runIfRequested() }) { exit(0) }
#endif

// 单实例快传：若 MSnip 已在菜单栏运行，带参数执行对应动作，无参数直接点击应用图标则呼出设置面板并 0.01s 退出
// 同时校验 `!isTerminated` 与内核 `kill(pid, 0)`，防止重启瞬间被 LaunchServices 尚未注销的旧 PID 缓存误杀
let myPID = ProcessInfo.processInfo.processIdentifier
let bundleID = Bundle.main.bundleIdentifier ?? "top.xy.msnip"
let alreadyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { app in
    let pid = app.processIdentifier
    guard pid != myPID, pid > 0, !app.isTerminated else { return false }
    return Darwin.kill(pid, 0) == 0 || errno == EPERM
}
if alreadyRunning {
    let cmd = MSnipLaunchCommand.parse(arguments: CommandLine.arguments) ?? .settings
    if cmd != .tray {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(MSnipLaunchCommand.ipcNotificationName),
            object: cmd.rawValue,
            userInfo: nil,
            deliverImmediately: true
        )
    }
    exit(0)
}

// 仅主实例挂载本地诊断日志（转发命令的第二实例 0.01s 即退出，不写日志）
DiagnosticLogging.bootstrap()

// 入口：菜单栏无主窗口常驻模式（不占用 Dock 栏，无轮询待机 0% CPU）
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { AppController() }
app.delegate = controller
app.run()
