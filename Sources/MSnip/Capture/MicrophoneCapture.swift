import AVFoundation
import CoreMedia
import Foundation
import MSnipCore

/// 纯原生 macOS 14+ 麦克风实时音频采集器（仅在用户主动开启麦克风旁白时按需申请权限与启动，录完立刻释放设备）
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "top.xy.msnip.mic", qos: .userInitiated)
    private let lock = NSLock()
    private var session: AVCaptureSession?
    private var callback: (@Sendable (CMSampleBuffer) -> Void)?
    private var isStopped = false

    static var isAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// 仅在用户主动点击开启麦克风时调用，绝不在启动或普通录屏时弹窗打扰
    static func requestPermissionIfNeeded() async -> Bool {
        let initial = AVCaptureDevice.authorizationStatus(for: .audio)
        switch initial {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    cont.resume(returning: ok)
                }
            }
            if !granted {
                let after = AVCaptureDevice.authorizationStatus(for: .audio)
                MSnipLog.warning(.recording, "Microphone access request not granted (afterStatus=\(after.rawValue))")
            }
            return granted
        case .denied, .restricted:
            MSnipLog.info(.recording, "Microphone access previously denied or restricted (status=\(initial.rawValue))")
            return false
        @unknown default:
            return false
        }
    }

    /// 启动默认麦克风采集并统一输出 48kHz 双声道 Float32 PCM，与 MP4 AAC 编码管线无缝衔接
    @discardableResult
    func start(onSampleBuffer: @escaping @Sendable (CMSampleBuffer) -> Void) -> Bool {
        guard Self.isAuthorized, let device = AVCaptureDevice.default(for: .audio) else {
            MSnipLog.warning(.recording, "Microphone unavailable or unauthorized; recording without mic")
            return false
        }
        lock.lock()
        isStopped = false
        callback = onSampleBuffer
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            let stopped = self.lock.withLock { self.isStopped }
            guard !stopped else { return }
            do {
                let capture = AVCaptureSession()
                let input = try AVCaptureDeviceInput(device: device)
                guard capture.canAddInput(input) else {
                    MSnipLog.warning(.recording, "Microphone AVCaptureSession rejected input")
                    return
                }
                capture.addInput(input)

                let output = AVCaptureAudioDataOutput()
                output.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: false
                ]
                output.setSampleBufferDelegate(self, queue: self.queue)
                guard capture.canAddOutput(output) else {
                    MSnipLog.warning(.recording, "Microphone AVCaptureSession rejected audio output")
                    return
                }
                capture.addOutput(output)
                capture.startRunning()
                self.lock.withLock {
                    if self.isStopped {
                        capture.stopRunning()
                    } else {
                        self.session = capture
                    }
                }
                MSnipLog.info(.recording, "Microphone capture started")
            } catch {
                MSnipLog.error(.recording, "Microphone capture start failed", error: error)
            }
        }
        return true
    }

    func stop() {
        let active: AVCaptureSession? = lock.withLock {
            isStopped = true
            callback = nil
            let s = session
            session = nil
            return s
        }
        if let active {
            queue.async {
                active.stopRunning()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid else { return }
        let cb: (@Sendable (CMSampleBuffer) -> Void)? = lock.withLock { isStopped ? nil : callback }
        cb?(sampleBuffer)
    }
}
