import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import Vision

/// 离线识别结构化输出（含多语种文本、二维码/条码载荷、表格结构、双模式排版文本及零驻留实况划词布局）
final class OCRRecognitionOutput: @unchecked Sendable {
    let qrPayloads: [String]
    let preservedText: String
    let mergedText: String
    let tableResult: OCRTableResult?
    let liveDocument: LiveTextDocument?

    init(
        qrPayloads: [String],
        preservedText: String,
        mergedText: String,
        tableResult: OCRTableResult?,
        liveDocument: LiveTextDocument? = nil
    ) {
        self.qrPayloads = qrPayloads; self.preservedText = preservedText; self.mergedText = mergedText
        self.tableResult = tableResult; self.liveDocument = liveDocument
    }

    var isEmpty: Bool {
        preservedText.isEmpty && qrPayloads.isEmpty
    }

    func formattedText(for mode: OCRLayoutMode) -> String {
        switch mode {
        case .preserveLines:   return preservedText
        case .mergeParagraphs: return mergedText
        }
    }

    var initialClipboardText: String {
        if !preservedText.isEmpty { return preservedText }
        return qrPayloads.joined(separator: "\n")
    }
}

/// 高精度离线文字、二维码与实况划词统一提取引擎（全部经 `--vision-worker` 独立子进程执行，主进程零神经网络内存驻留）：
/// - 对 @1x / 小图执行自适应 1.5×~2.5× 超分放大、同色安全留白与 SIMD 温和锐化，调用 `VNRecognizeTextRequest`（`Revision3` + `.accurate`）；
/// - 需要原图划词时在同一轮推理中提取逐字符归一化边界，直接驱动自绘 `LiveTextImageView`，彻底摆脱主进程 `VisionKit` 堆碎片。
enum VisionTextExtractor {
    private static let ocrLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]

    /// 轻量后台二维码/条形码快速扫描（返回归一化位置框与类型，优先走独立 Vision 子进程，主进程零神经网络内存驻留）
    static func detectBarcodeItemsOffMain(cgImage: CGImage) async -> [DetectedBarcode] {
        let resp = await VisionWorkerClient.shared.request(op: .barcodes, image: cgImage)
        if !resp.barcodeItems.isEmpty { return resp.barcodeItems }
        return resp.barcodes.map { DetectedBarcode(payload: $0) }
    }


    /// 离线扫描选区中的隐私敏感子串（API Key / 邮箱 / 手机号 / 身份证 / IP / 银行卡），返回精确局部归一化边界框（左下角 `0..1`）。
    /// 识字偶尔会整行漏掉（如已经很清晰的 2x 截图再放大锐化后）或把 @ 认成 0：增强图与原图各识别一遍，结果取并集；
    /// 同一个邮箱只要有一处认对，图里其他被认错的写法也一并遮住
    static func detectSensitiveBoxesOffMain(cgImage: CGImage) async -> [CGRect] {
        (await VisionWorkerClient.shared.request(op: .sensitiveBoxes, image: cgImage)).sensitiveBoxes
    }

    /// 提取段落级聚合块（归一化左下角坐标系 `0..1`），供页内段落原位翻译渲染
    static func recognizeParagraphsOffMain(cgImage: CGImage) async -> [OCRParagraphBlock] {
        let (observations, _) = await performAccurateVisionOCR(cgImage: cgImage, exactCodeMode: false, detectBarcodes: false)
        return OCRParagraphGrouper.group(observations)
    }

    private static let supportedBarcodes: [VNBarcodeSymbology] = [
        .qr, .ean13, .ean8, .code128, .code39, .upce, .aztec, .pdf417, .dataMatrix
    ]


    /// 纯子进程离线文字 + 二维码识字（`includeLiveDocument == true` 时顺带返回逐字实况划词文档，免跑两遍推理）
    static func recognizeTextOnlyOffMain(
        cgImage: CGImage,
        exactCodeMode: Bool = false,
        includeLiveDocument: Bool = false
    ) async -> OCRRecognitionOutput {
        let resp = await VisionWorkerClient.shared.request(
            op: .ocr,
            image: cgImage,
            exactCodeMode: exactCodeMode,
            detectBarcodes: true,
            includeCharBoxes: includeLiveDocument
        )
        let observations = resp.observations
        let qrList = resp.barcodes
        let preserved = OCRTextFormatter.format(observations, mode: .preserveLines)
        let merged = OCRTextFormatter.format(observations, mode: .mergeParagraphs)
        let table = OCRTableFormatter.extractTable(from: observations, imageSize: CGSize(width: cgImage.width, height: cgImage.height))
        let doc: LiveTextDocument? = includeLiveDocument
            ? LiveTextDocument(observations: observations, barcodes: resp.barcodeItems)
            : nil
        return OCRRecognitionOutput(
            qrPayloads: qrList,
            preservedText: preserved,
            mergedText: merged,
            tableResult: table,
            liveDocument: doc
        )
    }

    /// 子进程实况划词 + 二维码分析（供贴图窗、历史预览窗与云端识字左图按需挂载）
    static func analyzeLiveTextOffMain(
        cgImage: CGImage,
        detectBarcodes: Bool = true
    ) async -> (document: LiveTextDocument, qrPayloads: [String]) {
        let resp = await VisionWorkerClient.shared.request(
            op: .ocr,
            image: cgImage,
            exactCodeMode: false,
            detectBarcodes: detectBarcodes,
            includeCharBoxes: true
        )
        let doc = LiveTextDocument(observations: resp.observations, barcodes: resp.barcodeItems)
        return (doc, resp.barcodes)
    }

    private static func performAccurateVisionOCR(
        cgImage: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool = true
    ) async -> ([OCRLineObservation], [String]) {
        let resp = await VisionWorkerClient.shared.request(
            op: .ocr,
            image: cgImage,
            exactCodeMode: exactCodeMode,
            detectBarcodes: detectBarcodes
        )
        return (resp.observations, resp.barcodes)
    }

    /// 进程内实际 Vision 统一执行入口（由 `--vision-worker` 子进程直接调用，亦作为子进程不可用/超时时的透明回退）
    static func runInProcess(
        op: VisionWorkerOp,
        cgImage: CGImage,
        exactCodeMode: Bool = false,
        detectBarcodes: Bool = false,
        includeCharBoxes: Bool = false,
        cpuFallback: Bool = false
    ) -> VisionWorkerResponse {
        switch op {
        case .ocr:
            let (obs, barcodeItems) = runAccurateVisionOCRInProcess(
                cgImage: cgImage,
                exactCodeMode: exactCodeMode,
                detectBarcodes: detectBarcodes,
                includeCharBoxes: includeCharBoxes,
                cpuFallback: cpuFallback
            )
            let repaired = cpuFallback ? obs : recoveringTableCells(in: cgImage, observations: obs)
            return VisionWorkerResponse(observations: repaired, barcodeItems: barcodeItems)
        case .formula:
            if !cpuFallback, let line = recognizeInlineFormula(in: cgImage) {
                return VisionWorkerResponse(observations: [line])
            }
            let (obs, _) = runAccurateVisionOCRInProcess(
                cgImage: cgImage, exactCodeMode: false, detectBarcodes: false, includeCharBoxes: false, cpuFallback: cpuFallback
            )
            return VisionWorkerResponse(observations: obs)
        case .barcodes:
            return VisionWorkerResponse(barcodeItems: runDetectBarcodesInProcess(cgImage: cgImage))
        case .sensitiveBoxes:
            return VisionWorkerResponse(sensitiveBoxes: runDetectSensitiveBoxesInProcess(cgImage: cgImage, cpuFallback: cpuFallback))
        }
    }

    private static func runDetectBarcodesInProcess(cgImage: CGImage) -> [DetectedBarcode] {
        let req = VNDetectBarcodesRequest()
        req.symbologies = supportedBarcodes
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
        let rawItems: [DetectedBarcode] = (req.results ?? []).compactMap { item in
            guard let s = item.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty else { return nil }
            return DetectedBarcode(
                payload: s,
                box: item.boundingBox,
                isQRCode: item.symbology == .qr
            )
        }
        return DetectedBarcode.deduplicated(rawItems)
    }

    private static func runDetectSensitiveBoxesInProcess(cgImage: CGImage, cpuFallback: Bool = false) -> [CGRect] {
        let prepared = OCRImagePreprocessor.prepare(cgImage)
        var lines: [(item: VNRecognizedTextObservation, text: VNRecognizedText, enhanced: Bool)] = []
        let passes = cpuFallback ? [false] : [true, false]
        for enhanced in passes {
            let target = enhanced ? prepared.cgImage : cgImage
            let textReq = makeAccurateTextRequest(exactCodeMode: true, imageHeight: target.height, cpuFallback: cpuFallback)
            try? VNImageRequestHandler(cgImage: target, options: [:]).perform([textReq])
            for item in textReq.results ?? [] {
                if let best = item.topCandidates(1).first { lines.append((item, best, enhanced)) }
            }
        }
        let hits = lines.map { SensitiveTextDetector.detect(in: $0.text.string) }
        let cores = SensitiveTextDetector.secretCores(of: hits.flatMap { $0 })

        var boxes: [CGRect] = []
        for (i, line) in lines.enumerated() {
            var ranges = SensitiveTextDetector.echoes(of: cores, in: line.text.string, excluding: hits[i])
            for hit in hits[i] { ranges.append(hit.range) }
            for range in ranges {
                let raw = (try? line.text.boundingBox(for: range))?.boundingBox ?? line.item.boundingBox
                let normBox = line.enhanced ? prepared.mapBoxBack(raw) : raw
                if normBox.width > 0.002 && normBox.height > 0.002 {
                    boxes.append(normBox)
                }
            }
        }
        return SensitiveTextDetector.mergeBoxes(boxes)
    }

    private static func runAccurateVisionOCRInProcess(
        cgImage: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool = true,
        includeCharBoxes: Bool = false,
        cpuFallback: Bool = false
    ) -> ([OCRLineObservation], [DetectedBarcode]) {
        // 超长图分段识别（见 OCRStripPlanner）：整张交给 Vision 会一个字都认不出
        let vertical = cgImage.height >= cgImage.width
        let longLength = vertical ? cgImage.height : cgImage.width
        let strips = OCRStripPlanner.strips(longLength: longLength, crossLength: vertical ? cgImage.width : cgImage.height)
        guard strips.count > 1 else {
            return recognizeSingleImage(
                cgImage, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes,
                includeCharBoxes: includeCharBoxes, cpuFallback: cpuFallback
            )
        }
        var observations: [OCRLineObservation] = []
        var barcodes: [DetectedBarcode] = []
        let total = CGFloat(max(1, longLength))
        for strip in strips {
            let r = strip.range
            let crop = vertical
                ? CGRect(x: 0, y: r.lowerBound, width: cgImage.width, height: r.count)
                : CGRect(x: r.lowerBound, y: 0, width: r.count, height: cgImage.height)
            guard let piece = cgImage.cropping(to: crop) else { continue }
            let (obs, found) = recognizeSingleImage(
                piece, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes,
                includeCharBoxes: includeCharBoxes, cpuFallback: cpuFallback
            )
            let span = CGFloat(r.count)
            for o in obs {
                let box = OCRStripPlanner.mapBox(o.box, strip: r, longLength: longLength, vertical: vertical)
                guard strip.owned.contains(OCRStripPlanner.centerPosition(of: box, longLength: longLength, vertical: vertical)) else { continue }
                let mappedEdges: [Float] = vertical || o.charEdges.isEmpty
                    ? o.charEdges
                    : o.charEdges.map { Float((CGFloat(r.lowerBound) + CGFloat($0) * span) / total) }
                observations.append(OCRLineObservation(box: box, text: o.text, charEdges: mappedEdges))
            }
            for bc in found {
                let mappedBox = OCRStripPlanner.mapBox(bc.box, strip: r, longLength: longLength, vertical: vertical)
                barcodes.append(DetectedBarcode(payload: bc.payload, box: mappedBox, isQRCode: bc.isQRCode))
            }
        }
        return (observations, DetectedBarcode.deduplicated(barcodes))
    }

    static func recognizeSingleImage(
        _ cgImage: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool,
        includeCharBoxes: Bool = false,
        cpuFallback: Bool = false
    ) -> ([OCRLineObservation], [DetectedBarcode]) {
        let prepared = OCRImagePreprocessor.prepare(cgImage)
        let textReq = makeAccurateTextRequest(exactCodeMode: exactCodeMode, imageHeight: prepared.cgImage.height, cpuFallback: cpuFallback)
        var requests: [VNRequest] = [textReq]
        var barcodeReq: VNDetectBarcodesRequest?
        if detectBarcodes {
            let bReq = VNDetectBarcodesRequest()
            bReq.symbologies = supportedBarcodes
            barcodeReq = bReq
            requests.append(bReq)
        }

        try? VNImageRequestHandler(cgImage: prepared.cgImage, options: [:]).perform(requests)

        var observations: [OCRLineObservation] = []
        for item in textReq.results ?? [] {
            guard let best = item.topCandidates(1).first else { continue }
            let text = OCRTextFormatter.sanitizeLine(best.string)
            guard !text.isEmpty else { continue }
            // 过滤极低置信度单字符随机噪点（防止图片纹理/图标被误识为孤立杂符）
            if text.count == 1 && best.confidence < 0.28 { continue }
            let mappedLineBox = prepared.mapBoxBack(item.boundingBox)
            let charEdges: [Float] = includeCharBoxes
                ? extractCharEdges(from: best, sanitizedText: text, lineBox: mappedLineBox, prepared: prepared)
                : []
            observations.append(OCRLineObservation(box: mappedLineBox, text: text, charEdges: charEdges))
        }

        var rawBarcodes: [DetectedBarcode] = []
        for item in barcodeReq?.results ?? [] {
            if let s = item.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                rawBarcodes.append(DetectedBarcode(
                    payload: s,
                    box: prepared.mapBoxBack(item.boundingBox),
                    isQRCode: item.symbology == .qr
                ))
            }
        }
        return (observations, DetectedBarcode.deduplicated(rawBarcodes))
    }

    /// 通过 `VNRecognizedText.boundingBox(for:)` 提取逐字归一化水平边界（与 `OCRTextFormatter.sanitizeLine` 一一对齐）
    private static func extractCharEdges(
        from candidate: VNRecognizedText,
        sanitizedText: String,
        lineBox: CGRect,
        prepared: OCRPreprocessedImage
    ) -> [Float] {
        let raw = candidate.string
        let targetChars = Array(sanitizedText)
        guard !targetChars.isEmpty else { return [] }
        // 找出原始字符串中每个在清理后保留下来的字符范围
        var rawRanges: [Range<String.Index>] = []
        rawRanges.reserveCapacity(targetChars.count)
        var idx = raw.startIndex
        var matchPos = 0
        while idx < raw.endIndex && matchPos < targetChars.count {
            let next = raw.index(after: idx)
            let stripped = String(raw[idx].unicodeScalars.filter {
                let v = $0.value
                return !((v >= 0x200B && v <= 0x200D) || v == 0xFEFF)
            })
            if stripped.count == 1, let ch = stripped.first, ch == targetChars[matchPos] {
                rawRanges.append(idx..<next)
                matchPos += 1
            }
            idx = next
        }
        guard rawRanges.count == targetChars.count else {
            return LiveTextLine.uniformCharEdges(lineBox: lineBox, count: targetChars.count)
        }
        var bounds: [(minX: CGFloat, maxX: CGFloat)?] = []
        bounds.reserveCapacity(rawRanges.count)
        for range in rawRanges {
            if let rect = (try? candidate.boundingBox(for: range))?.boundingBox {
                let mapped = prepared.mapBoxBack(rect)
                bounds.append((mapped.minX, mapped.maxX))
            } else {
                bounds.append(nil)
            }
        }
        return LiveTextLine.buildCharEdges(lineBox: lineBox, charBounds: bounds)
    }

    static func makeAccurateTextRequest(
        exactCodeMode: Bool,
        imageHeight: Int = 0,
        cpuFallback: Bool = false
    ) -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest()
        req.revision = VNRecognizeTextRequestRevision3
        req.automaticallyDetectsLanguage = true
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = !exactCodeMode
        req.recognitionLanguages = ocrLanguages
        // 过滤小于 6px 的图标微噪点，防止大图/复杂 UI 上 Vision 耗时暴涨，同时完整保留 8–9px 小号字
        req.minimumTextHeight = imageHeight > 0 ? Float(min(0.006, 6.0 / CGFloat(imageHeight))) : 0.0
        if cpuFallback { pinToCPU(req) }
        return req
    }

    /// 子进程超时后的回退：仍用高精度（`.fast` 只认 6 种拉丁语言，中日韩会认不出），只用处理器计算，避开可能卡住的神经网络引擎。
    /// 模型没编译过时这条路一样要先编译（实测约 17 秒），所以第一次编译期间不走回退，而是等子进程编完
    private static func pinToCPU(_ req: VNRequest) {
        guard let stages = try? req.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                req.setComputeDevice(cpu, for: stage)
            }
        }
    }
}
