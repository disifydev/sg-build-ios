import SwiftUI
import AVFoundation
import Photos
import Contacts
import UserNotifications

/// Разрешения приложения в одном месте: что выдано, кнопка «Разрешить» (системный запрос),
/// если уже запрещено — «Открыть настройки». После первого запроса пункт появляется и в Настройках iPhone.
@MainActor
@Observable
final class PermissionsModel {
    enum State { case unknown, granted, denied, limited }

    var mic: State = .unknown
    var camera: State = .unknown
    var photos: State = .unknown
    var contacts: State = .unknown
    var push: State = .unknown

    func refresh() async {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: mic = .granted
        case .denied: mic = .denied
        default: mic = .unknown
        }
        camera = Self.av(AVCaptureDevice.authorizationStatus(for: .video))
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized: photos = .granted
        case .limited: photos = .limited
        case .denied, .restricted: photos = .denied
        default: photos = .unknown
        }
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: contacts = .granted
        case .denied, .restricted: contacts = .denied
        case .notDetermined: contacts = .unknown
        default: contacts = .limited
        }
        let s = await UNUserNotificationCenter.current().notificationSettings()
        switch s.authorizationStatus {
        case .authorized, .provisional, .ephemeral: push = .granted
        case .denied: push = .denied
        default: push = .unknown
        }
    }

    private static func av(_ s: AVAuthorizationStatus) -> State {
        switch s {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        default: return .unknown
        }
    }

    func requestMic() async {
        _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { ok in c.resume(returning: ok) }
        }
        await refresh()
    }

    func requestCamera() async {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        await refresh()
    }

    func requestPhotos() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        await refresh()
    }

    func requestContacts() async {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
        await refresh()
    }

    func requestPush() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refresh()
        if push == .granted { UIApplication.shared.registerForRemoteNotifications() }
    }

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// Блок «Разрешения» для экрана «Конфиденциальность».
struct PermissionsSection: View {
    @State private var model = PermissionsModel()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Cap("Разрешения")
            VStack(spacing: 0) {
                row(first: true, icon: "mic.fill", color: Pal.red, title: "Микрофон", note: "голосовые и кружки", state: model.mic) { await model.requestMic() }
                row(icon: "camera.fill", color: Pal.gray, title: "Камера", note: "кружки", state: model.camera) { await model.requestCamera() }
                row(icon: "photo.fill", color: Pal.orange, title: "Сохранение фото", note: "фото и видео из переписки в галерею", state: model.photos) { await model.requestPhotos() }
                row(icon: "person.crop.circle.fill", color: Pal.green, title: "Контакты", note: "имена клиентов из телефонной книги", state: model.contacts) { await model.requestContacts() }
                row(icon: "bell.badge.fill", color: Pal.red, title: "Уведомления", note: "новые сообщения", state: model.push) { await model.requestPush() }
            }
            .card()
            Foot("Фото и видео для отправки выбираются без доступа ко всей галерее. Запрещённое включается в Настройках iPhone → Sguardo.")
        }
        .task { await model.refresh() }
        .onChange(of: phase) { _, p in if p == .active { Task { await model.refresh() } } }
    }

    private func row(first: Bool = false, icon: String, color: Color, title: String, note: String,
                     state: PermissionsModel.State, request: @escaping () async -> Void) -> some View {
        GroupRow(first: first, sep: 52) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(Pal.fg)
                Text(note).font(Typo.body(13)).foregroundStyle(Pal.fg2).lineLimit(1)
            }
            Spacer(minLength: 6)
            switch state {
            case .granted:
                Text("Разрешено").font(Typo.body(15)).foregroundStyle(Pal.green)
            case .limited:
                Button("Частично") { PermissionsModel.openSettings() }.font(Typo.body(15)).foregroundStyle(Pal.orange)
            case .denied:
                Button("Настройки") { PermissionsModel.openSettings() }.font(Typo.body(15, .semibold)).foregroundStyle(Pal.acc)
            case .unknown:
                Button("Разрешить") { haptic(); Task { await request() } }.font(Typo.body(15, .semibold)).foregroundStyle(Pal.acc)
            }
        }
        .padding(.vertical, 4)
    }
}
