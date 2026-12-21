import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 识字的统一出口与静默识字流程。截图、长截图、贴图、速览卡、暂存架、菜单栏历史都走 `presentOCR`，
/// 按「默认展示方式」决定静默直拷还是打开双栏（见 `OCRDefaultPresentation.decide`）。
extension AppController {
    /// `optionHeld` 为真时换成另一种方式（静默 ↔ 双栏）
    func presentOCR(img: CGImage, scale: CGFloat, screen: NSScreen, isLongImage: Bool = false, optionHeld: Bool = false) {
        let s = max(1, scale)
        let decision = config.ocrPresentation.decide(
            imageSizePt: CGSize(width: CGFloat(img.width) / s, height: CGFloat(img.height) / s),
            screenSizePt: screen.frame.size, isLongImage: isLongImage, optionHeld: optionHeld,
            policy: config.ocrAutoPolicy
        )
        if decision.opensDualPane {
            ocrController.present(cgImage: img, scaleFactor: scale, screen: screen, autoTranslate: false)
        } else {
            performSilentOCRCopy(img: img, scale: scale, screen: screen, reviewsLongResult: decision.reviewsLongResult)
        }
    }

    /// 关闭截图后在后台识别并复制。识别期间提示一直显示、两秒后带上已等待的秒数，可点「改看双栏」放弃静默改开双栏；
    /// `reviewsLongResult` 为真且识别出大段文字时，复制后再打开双栏核对
    func performSilentOCRCopy(img: CGImage, scale: CGFloat, screen: NSScreen, reviewsLongResult: Bool = false) {
        silentOCRToken &+= 1
        let token = silentOCRToken
        let ocrCfg = OCRRecognitionConfig.load()
        let label = ocrCfg.engineKind == .appleVision ? L("正在离线识字…") : L("正在用「%@」识字…", ocrCfg.engineKind.shortName)
        let pending = ToastHUD.showPending(message: label, actionTitle: L("改看双栏 ›")) { [weak self] in
            guard let self, self.silentOCRToken == token else { return }
            self.silentOCRToken &+= 1
            self.ocrController.present(cgImage: img, scaleFactor: scale, screen: screen, autoTranslate: false)
        }
        silentOCRPending = pending
        let started = Date()
        let ticker = Self.waitTicker { [weak self] in
            guard let self, self.silentOCRToken == token, pending.isActive else { return false }
            let seconds = Int(Date().timeIntervalSince(started))
            let preparing = VisionWorkerClient.shared.isPreparationWaitActive
            if seconds >= 2 {
                pending.update(message: L("%@ 已等待 %@ 秒", preparing ? Self.visionPreparationTitle : label, seconds),
                               subtitle: preparing ? Self.visionPreparationNote : nil)
            }
            return true
        }
        let job = SilentOCRJob(token: token, img: img, scale: scale, screen: screen, reviewsLongResult: reviewsLongResult, ticker: ticker, pending: pending)

        guard ocrCfg.engineKind != .appleVision else { runAppleVisionSilentOCR(job, fallbackNote: nil); return }
        let engine = ocrCfg.engineKind
        let activeID = TranslationService.shared.settings.activeProfileID
        let profiles = VisionLLMOCRService.availableVisionLLMProfiles()
        Task { @MainActor [weak self] in
            do {
                let out = try await CloudOCRService.recognizeText(
                    image: img, engine: engine, config: ocrCfg, activeProfileID: activeID, profiles: profiles
                )
                guard let self, self.silentOCRToken == token else { job.finishPending(); return }
                job.finishPending()
                ClipboardAndSave.copyText(out.text)
                self.reportSilentOCR(job, message: L("✓ 已用「%@」识别 %@ 字并复制", out.providerName, out.text.count), note: nil,
                                     needsReview: OCRAutoPresentation.needsReview(text: out.text, hasTable: false, policy: self.config.ocrAutoPolicy),
                                     seed: OCRDualPaneSeed(nonAppleOutcome: out, nonAppleEngine: engine))
            } catch {
                guard let self, self.silentOCRToken == token else { job.finishPending(); return }
                self.runAppleVisionSilentOCR(job, fallbackNote: L("⚠ %@失败，已回退离线：%@", engine.shortName, error.localizedDescription))
            }
        }
    }

    private func runAppleVisionSilentOCR(_ job: SilentOCRJob, fallbackNote: String?) {
        Task { @MainActor [weak self] in
            let output = await VisionTextExtractor.recognizeTextOnlyOffMain(cgImage: job.img)
            guard let self, self.silentOCRToken == job.token else { job.finishPending(); return }
            job.finishPending()
            if !output.qrPayloads.isEmpty, output.preservedText.isEmpty {
                if output.qrPayloads.count == 1, let qr = output.qrPayloads.first {
                    ClipboardAndSave.copyText(qr)
                    let lower = qr.lowercased(), parsed = URL(string: qr)
                    let link = (lower.hasPrefix("http://") || lower.hasPrefix("https://")) ? parsed : nil
                    ToastHUD.show(message: L("✓ 已静默识别二维码并复制"), subtitle: fallbackNote ?? qr,
                                  actionTitle: link != nil ? L("打开链接 ›") : nil, compact: true, logFailure: false,
                                  onAction: link.map { url in { NSWorkspace.shared.open(url) } })
                } else {
                    let all = output.qrPayloads.joined(separator: "\n")
                    ClipboardAndSave.copyText(all)
                    ToastHUD.show(message: L("✓ 已复制全部 %@ 项二维码内容", output.qrPayloads.count), subtitle: fallbackNote, compact: true)
                }
                return
            }
            let text = output.initialClipboardText
            guard !text.isEmpty else { ToastHUD.show(message: L("选区内未检测到可识别文字或二维码"), subtitle: fallbackNote); return }
            ClipboardAndSave.copyText(text)
            self.reportSilentOCR(job, message: L("✓ 已静默识别 %@ 字并复制", text.count), note: fallbackNote,
                                 needsReview: OCRAutoPresentation.needsReview(text: output.preservedText, hasTable: output.tableResult != nil, policy: self.config.ocrAutoPolicy),
                                 seed: OCRDualPaneSeed(appleOutput: output, fallbackWarning: fallbackNote))
        }
    }

    /// 已复制后的提示。文字很多又是「自动」选的静默时，直接打开双栏核对，免得大段文字没对照就拿去用
    private func reportSilentOCR(_ job: SilentOCRJob, message: String, note: String?, needsReview: Bool, seed: OCRDualPaneSeed) {
        let openPane: () -> Void = { [weak self] in
            self?.ocrController.present(cgImage: job.img, scaleFactor: job.scale, screen: job.screen, autoTranslate: false, seed: seed)
        }
        if job.reviewsLongResult && needsReview {
            openPane()
            ToastHUD.show(message: L("%@ · 内容较多，已打开双栏对照", message), subtitle: note)
        } else {
            ToastHUD.show(message: message, subtitle: note, actionTitle: L("双栏查看 ›"), onAction: openPane)
        }
    }
}

/// 一次静默识字的上下文；`token` 变了（又发起了一次，或点了「改看双栏」）就丢弃结果
extension AppController {
    static var visionPreparationTitle: String { L("正在准备识字模型") }
    static var visionPreparationNote: String { L("首次使用约需半分钟，只需一次") }

    /// 启动约 45 秒后在后台预热离线识字模型，并在用户等系统第一次编译模型时给出提示
    func setupVisionModelPreparation() {
        NotificationCenter.default.addObserver(forName: .msnipVisionPreparationWait, object: nil, queue: .main) { [weak self] note in
            let active = note.object as? Bool ?? false
            MainActor.assumeIsolated { self?.showVisionPreparationWait(active) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { VisionWorkerClient.shared.prewarmIfNeeded() }
    }

    private func showVisionPreparationWait(_ active: Bool) {
        visionPrepTicker?.invalidate(); visionPrepTicker = nil
        guard active else {
            if visionPrepToast?.isActive == true { visionPrepToast?.dismiss() }
            visionPrepToast = nil
            return
        }
        // 静默识字的提示还在：它每秒刷新时会自己换成这段说明
        if silentOCRPending?.isActive == true { return }
        let started = Date()
        let toast = ToastHUD.showPending(message: L("%@ 已等待 %@ 秒", Self.visionPreparationTitle, 3), actionTitle: L("知道了")) {}
        toast.update(message: L("%@ 已等待 %@ 秒", Self.visionPreparationTitle, 3), subtitle: Self.visionPreparationNote)
        visionPrepToast = toast
        visionPrepTicker = Self.waitTicker {
            guard toast.isActive else { return false }
            toast.update(message: L("%@ 已等待 %@ 秒", Self.visionPreparationTitle, Int(Date().timeIntervalSince(started)) + 3),
                         subtitle: Self.visionPreparationNote)
            return true
        }
    }

    private static func waitTicker(_ update: @escaping @MainActor @Sendable () -> Bool) -> Timer {
        let ticker = Timer(timeInterval: 1, repeats: true) { timer in
            let keep = MainActor.assumeIsolated { update() }
            if !keep { timer.invalidate() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        return ticker
    }
}

private struct SilentOCRJob {
    let token: UInt64
    let img: CGImage
    let scale: CGFloat
    let screen: NSScreen
    let reviewsLongResult: Bool
    let ticker: Timer
    let pending: ToastHUD.PendingToast

    @MainActor func finishPending() {
        ticker.invalidate()
        pending.dismiss()
    }
}
