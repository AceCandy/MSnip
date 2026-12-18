import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 拼图工作室主控制器与通用原窗口内嵌编辑器的状态桥接扩展
extension CollageStudioController {
    func wireInlineEditorCallbacks() {
        inlineEditor.onBack = { [weak self] in self?.layoutUI() }
        inlineEditor.onApplySourceItem = { [weak self] idx, updated in self?.applyEditedSourceItem(at: idx, cgImage: updated) }
        inlineEditor.onRevertSourceItem = { [weak self] idx in self?.revertSourceItem(at: idx) }
        inlineEditor.onCommitStitched = { [weak self] baked, base, doc, geoMod in
            guard let self else { return }
            if !doc.isEmpty || geoMod {
                self.editedCollageOverride = baked; self.collageEditorBase = base
                self.collageEditorDoc = doc; self.collageEditorGeoModified = geoMod
            } else { self.resetCollageEdits() }
            self.syncAnnotateButtonBadge(); self.layoutUI(); self.schedulePreviewRender()
        }
        inlineEditor.onRevertStitched = { [weak self] in
            guard let self else { return }
            self.resetCollageEdits(); self.layoutUI(); self.schedulePreviewRender()
        }
        inlineEditor.onExportStitched = { [weak self] img, scale, act in
            let mapped: ExportAction
            switch act {
            case .copy: mapped = .copy
            case .pin: mapped = .pin
            case .save, .saveAs: mapped = .save
            }
            self?.deliverStitchedExport(img, scale: scale, action: mapped)
        }
    }

    func resetCollageEdits() {
        editedCollageOverride = nil; collageEditorBase = nil
        collageEditorDoc = AnnotationDocument(); collageEditorGeoModified = false
        syncAnnotateButtonBadge()
    }

    func clearDiscardedBackup() {
        backupExpireWork?.cancel(); backupExpireWork = nil
        lastDiscardedCollageBackup = nil
    }

    func invalidateCollageEditsAndRender() {
        if items.isEmpty {
            clearDiscardedBackup(); resetCollageEdits(); schedulePreviewRender(); return
        }
        if let ov = editedCollageOverride, let base = collageEditorBase {
            clearDiscardedBackup()
            lastDiscardedCollageBackup = (ov, base, collageEditorDoc, collageEditorGeoModified)
            let expire = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.clearDiscardedBackup() } }
            backupExpireWork = expire
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.5, execute: expire)
            resetCollageEdits()
            ToastHUD.show(message: L("拼图参数已调整，原合成标注已暂存"), actionTitle: L("恢复标注 ›")) { [weak self] in
                self?.restoreDiscardedCollageEdits()
            }
        } else {
            resetCollageEdits()
        }
        schedulePreviewRender()
    }

    func restoreDiscardedCollageEdits() {
        guard !items.isEmpty, let bak = lastDiscardedCollageBackup else { clearDiscardedBackup(); return }
        editedCollageOverride = bak.override; collageEditorBase = bak.base
        collageEditorDoc = bak.doc; collageEditorGeoModified = bak.geoMod
        clearDiscardedBackup()
        syncAnnotateButtonBadge(); schedulePreviewRender()
    }

    func syncAnnotateButtonBadge() {
        let active = (editedCollageOverride != nil)
        annotateBtn?.title = active ? L("已标注") : L("标注")
        annotateBtn?.style = active ? .amberSoft : .ghost
    }

    func openSourceEditor(at index: Int) {
        guard items.indices.contains(index) else { return }
        colorPopover.closeIfShown()
        let it = items[index]
        inlineEditor.enter(title: L("素材 #%@", index + 1), cgImage: it.cgImage, scaleFactor: it.scaleFactor,
                           mode: .sourceItem(index: index, hasBackup: it.originalBackup != nil))
        layoutUI()
    }

    func openCollageEditor() {
        colorPopover.closeIfShown()
        let refScale = items.last?.scaleFactor ?? 2.0
        if let existingBase = collageEditorBase {
            inlineEditor.enter(title: L("标注合成拼图"), cgImage: existingBase, scaleFactor: refScale,
                               mode: .stitchedCollage(hasRevert: editedCollageOverride != nil),
                               initialDoc: collageEditorDoc, alreadyModifiedGeometry: collageEditorGeoModified)
            layoutUI(); return
        }
        let imgs = items.map(\.cgImage), opts = options
        guard !imgs.isEmpty else { return }
        Task { @MainActor [weak self] in
            let hd = await Task.detached(priority: .userInitiated) { ImageCollageStitcher.stitch(images: imgs, options: opts, maxRefSide: 2400) }.value
            guard let self, let hd else { return }
            self.inlineEditor.enter(title: L("标注合成拼图"), cgImage: hd, scaleFactor: refScale, mode: .stitchedCollage(hasRevert: false))
            self.layoutUI()
        }
    }

    func applyEditedSourceItem(at index: Int, cgImage: CGImage) {
        guard items.indices.contains(index) else { layoutUI(); return }
        if items[index].originalBackup == nil { items[index].originalBackup = items[index].cgImage }
        items[index].cgImage = cgImage
        items[index].thumbnail = ImageOrientationLoader.makeThumbnailNSImage(from: cgImage, maxPixelSize: 240)
        reloadFilmstrip(); layoutUI(); invalidateCollageEditsAndRender()
    }

    func applyEditedStitchedCollage(_ baked: CGImage) {
        editedCollageOverride = baked
        collageEditorBase = baked
        collageEditorDoc = AnnotationDocument()
        collageEditorGeoModified = true
        syncAnnotateButtonBadge()
        layoutUI()
        schedulePreviewRender()
    }

    func transformSourceItem(at index: Int, using fn: (CGImage) -> CGImage?) {
        guard items.indices.contains(index), let next = fn(items[index].cgImage) else { return }
        applyEditedSourceItem(at: index, cgImage: next)
    }

    func revertSourceItem(at index: Int) {
        guard items.indices.contains(index), let orig = items[index].originalBackup else { layoutUI(); return }
        items[index].cgImage = orig; items[index].originalBackup = nil
        items[index].thumbnail = ImageOrientationLoader.makeThumbnailNSImage(from: orig, maxPixelSize: 240)
        reloadFilmstrip(); layoutUI(); invalidateCollageEditsAndRender()
    }
}
