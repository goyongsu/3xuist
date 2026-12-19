import SwiftUI
import AppKit

@MainActor
struct AppUpdateSheet: View {
    @ObservedObject var updater: AppUpdateStore
    @Environment(\.dismiss) private var dismiss
    @State private var section = "Обновление"
    @State private var selectedRelease: Int?

    private var chosen: AppRelease? {
        if let selectedRelease, let release = updater.visibleReleases.first(where: { $0.id == selectedRelease }) { return release }
        return updater.available ?? updater.visibleReleases.first
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Picker("Раздел", selection: $section) {
                Text("Обновление").tag("Обновление")
                Text("История релизов").tag("История релизов")
                Text("Загрузки").tag("Загрузки")
            }
            .pickerStyle(.segmented).padding(.horizontal, 22).padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if section == "Обновление" { updateContent }
                    else if section == "История релизов" { releaseHistory }
                    else { downloads }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
            if updater.downloading || updater.downloadMessage != nil {
                Divider()
                transfer
            }
            Divider()
            HStack {
                Link("GitHub Releases", destination: AppReleaseService.releasesPage)
                    .font(.subheadline)
                Spacer()
                Button("Закрыть") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 660, height: 590)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().scaledToFit().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text("Обновление приложения").font(.title2.weight(.semibold))
                Text("3xuist · \(updater.installedLabel)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await updater.check(force: true) }
            } label: {
                HStack(spacing: 7) {
                    if updater.checking { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                    Text(updater.checking ? "Проверка…" : "Проверить")
                }
            }
            .disabled(updater.checking)
            .help("Проверить опубликованные версии на GitHub")
        }
        .padding(20)
    }

    private var updateContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusCard
            if let error = updater.checkError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(Color.orange)
                    .textSelection(.enabled)
                if !updater.releases.isEmpty {
                    Text("Показаны данные последней успешной проверки.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let release = updater.available {
                if updater.skippedTag == release.tag_name {
                    HStack {
                        Text("Эта версия пропущена").foregroundStyle(.secondary)
                        Spacer()
                        Button("Снова показывать") { updater.unskip() }
                    }.font(.subheadline)
                }
                releaseDetails(release)
                HStack {
                    if updater.skippedTag != release.tag_name {
                        Button("Пропустить эту версию") { updater.skip(release) }
                            .buttonStyle(.borderless)
                    }
                    Spacer()
                    Link("Открыть релиз", destination: release.page)
                }.font(.subheadline)
            } else if updater.lastCheck != nil && updater.checkError == nil && !updater.checking {
                Text(updater.current == nil ? "Версию установленного приложения не удалось определить." :
                        (updater.visibleReleases.isEmpty ? "Нет опубликованных релизов в выбранном канале." : "Нет более новой опубликованной версии в выбранном канале."))
                    .foregroundStyle(.secondary)
            } else if updater.checking && updater.releases.isEmpty {
                HStack { ProgressView(); Text("Получаем опубликованные релизы GitHub…").foregroundStyle(.secondary) }
            }
            settings
        }
    }

    private var statusTitle: String {
        if updater.checking { return "Проверка релизов" }
        if updater.checkError != nil { return "Проверка не завершена" }
        if updater.hasNewUpdate { return "Доступно обновление" }
        if updater.available != nil { return "Версия пропущена" }
        if updater.lastCheck != nil && updater.current != nil { return updater.visibleReleases.isEmpty ? "Нет опубликованных релизов" : "Новых версий нет" }
        return "Проверить наличие обновлений"
    }
    private var statusIcon: String {
        if updater.checkError != nil { return "exclamationmark.circle" }
        if updater.hasNewUpdate { return "arrow.down.circle.fill" }
        return updater.lastCheck != nil ? "checkmark.circle" : "arrow.clockwise.circle"
    }
    private var statusColor: Color {
        if updater.checkError != nil { return .orange }
        return updater.hasNewUpdate ? .accentColor : .secondary
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: statusIcon).font(.system(size: 21)).foregroundStyle(statusColor)
                Text(statusTitle).font(.headline)
                Spacer()
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Установленная версия").font(.caption).foregroundStyle(.secondary)
                    Text(updater.installedLabel).font(.title3.weight(.semibold)).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Доступная версия").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: updater.available?.tag_name ?? "—")
                        .font(.title3.weight(.semibold)).foregroundStyle(updater.hasNewUpdate ? Color.accentColor : Color.primary)
                        .monospacedDigit()
                }
                Spacer()
            }
            if let date = updater.lastCheck {
                Text("Последняя успешная проверка: \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let attempt = updater.lastAttempt, updater.checkError != nil {
                Text("Последняя попытка: \(attempt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var settings: some View {
        GroupBox("Настройки проверки") {
            VStack(alignment: .leading, spacing: 11) {
                Toggle("Проверять автоматически (раз в сутки)", isOn: $updater.autoCheck)
                Toggle("Получать предварительные версии (alpha, beta, RC)", isOn: $updater.includePrereleases)
                Text("Проверяется только публичный репозиторий GitHub. Архивы никогда не скачиваются и не устанавливаются автоматически.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
        }
    }

    private func releaseDetails(_ release: AppRelease) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: release.title).font(.headline).lineLimit(2)
                if release.isPrerelease {
                    Text("Предрелиз").font(.caption.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.orange.opacity(0.13), in: Capsule())
                        .foregroundStyle(Color.orange)
                }
                Spacer()
                if let date = release.published_at {
                    Text(date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                }
            }
            GroupBox("Что нового") {
                Text(verbatim: release.notes)
                    .font(.subheadline).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(5)
            }
            assetRow(.source, release: release)
            assetRow(.universal, release: release)
            Text("Рекомендуем локальную сборку из исходников через Build.command. Готовый ZIP может вызвать предупреждение macOS: он может не иметь Developer ID и нотаризации. Не отключайте Gatekeeper.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link("Инструкция по установке", destination: AppReleaseService.guidePage).font(.subheadline)
        }
    }

    private func assetRow(_ kind: AppReleaseAssetKind, release: AppRelease) -> some View {
        let asset = release.asset(kind)
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: kind == .source ? "doc.zipper" : "app.badge")
                .font(.system(size: 24)).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(kind.title).font(.subheadline.weight(.semibold))
                if kind == .source { Text("Рекомендуемый способ").font(.caption.weight(.medium)).foregroundStyle(Color.green) }
                if let asset {
                    Text("\(bytes(asset.size)) · \(asset.expectedSHA256 == nil ? "SHA-256 не опубликована" : "SHA-256 доступна")")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Архив не прикреплён к релизу или не прошёл проверку метаданных.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button("Скачать") { updater.requestDownload(kind, release: release) }
                .disabled(asset == nil || updater.downloading)
                .buttonStyle(.bordered)
                .help(kind == .source ? "Выбрать папку и скачать исходники" : "Выбрать папку и скачать готовый ZIP")
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)) }
    }

    private var releaseHistory: some View {
        VStack(alignment: .leading, spacing: 14) {
            if updater.visibleReleases.isEmpty {
                Text("Нет доступных релизов в выбранном канале.").foregroundStyle(.secondary)
            } else {
                Picker("Релиз", selection: Binding<Int?>(get: { chosen?.id }, set: { selectedRelease = $0 })) {
                    ForEach(updater.visibleReleases) { release in
                        Text(verbatim: release.tag_name + (release.isPrerelease ? " · Предрелиз" : "")).tag(Optional(release.id))
                    }
                }
                if let release = chosen {
                    releaseDetails(release)
                    Link("Открыть на GitHub", destination: release.page).font(.subheadline)
                }
            }
        }
    }

    private var downloads: some View {
        VStack(alignment: .leading, spacing: 12) {
            if updater.history.isEmpty {
                ContentUnavailableView("Загрузок пока нет", systemImage: "tray.and.arrow.down",
                                       description: Text("Здесь сохраняется история скачивания архивов приложения."))
            } else {
                ForEach(updater.history) { record in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: record.path == nil ? "exclamationmark.circle" : "doc.zipper")
                            .font(.title3).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: record.filename).font(.subheadline.weight(.medium)).textSelection(.enabled)
                            Text("\(record.tag) · \(record.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: record.outcome).font(.caption)
                            if record.path != nil {
                                Text(record.checkedSHA256 ? "SHA-256 совпала" : "Без опубликованной SHA-256")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if record.path != nil {
                            Button { updater.reveal(record) } label: { Image(systemName: "folder") }
                                .disabled(record.fileURL == nil)
                                .help(record.fileURL == nil ? "Файл больше не находится в сохранённой папке" : "Показать архив в Finder")
                                .accessibilityLabel("Показать в Finder")
                        }
                    }
                    Divider()
                }
            }
        }
    }

    private var transfer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: updater.downloadMessage ?? "").font(.subheadline.weight(.medium))
                Spacer()
                if updater.downloading {
                    Button(updater.cancelling ? "Отмена…" : "Отменить") { updater.cancelDownload() }
                        .disabled(updater.cancelling)
                } else if let last = updater.history.first, last.fileURL != nil {
                    Button("Показать в Finder") { updater.reveal(last) }
                }
            }
            if let progress = updater.progress {
                Text(verbatim: updater.activeAssetName ?? "").font(.caption).foregroundStyle(.secondary)
                if progress.verifying { ProgressView().progressViewStyle(.linear) }
                else {
                    ProgressView(value: progress.fraction)
                    HStack {
                        Text("\(bytes(progress.received)) / \(bytes(progress.total))")
                        Spacer()
                        Text("\(bytes(Int64(max(0, progress.bytesPerSecond))))/с · \(Int(progress.fraction * 100))%")
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
