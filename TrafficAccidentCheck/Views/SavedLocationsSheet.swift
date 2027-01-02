import CoreLocation
import SwiftUI

/// お気に入り保存した地点を危険度スコア順に比較・ジャンプできるシート。
struct SavedLocationsSheet: View {
    @Binding var savedLocations: [SavedLocationItem]
    var isSafeForInterruptions: Bool = true
    let onSelectLocation: (SavedLocationItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var purchaseManager = StorePurchaseManager.shared
    @State private var isShowingFirstClearAlert = false
    @State private var isShowingSecondClearAlert = false
    @State private var isShowingPaywall = false
    @State private var pdfReportURL: URL?
    @State private var rewardErrorMessage: String?

    private var sortedLocations: [SavedLocationItem] {
        savedLocations.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.savedAt > rhs.savedAt
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if savedLocations.isEmpty {
                    ContentUnavailableView(
                        "お気に入り地点はまだありません",
                        systemImage: "star.slash",
                        description: Text("地図上部の危険度バーを開き「お気に入り保存」を押すと、自宅や通学路・引っ越し候補の危険度を一覧で比較できます。")
                    )
                } else {
                    List {
                        Section {
                            ForEach(sortedLocations) { item in
                                Button {
                                    onSelectLocation(item)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: item.dangerLevel.symbolName)
                                            .font(.title3)
                                            .foregroundStyle(colorFor(item.dangerLevel))

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.name)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.primary)
                                            let r = Int(item.radiusMeters)
                                            let radiusText = r >= 1000 ? "\(r / 1000)km" : "\(r)m"
                                            Text(
                                                String(
                                                    format: L10n.tr("半径%@・人身%d件（死亡%d件）"),
                                                    radiusText,
                                                    item.totalAccidents,
                                                    item.fatalAccidents
                                                )
                                            )
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            if item.radiusMeters <= 100 {
                                                Text("※スコアは半径300m圏の事故密度で算出")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }

                                        Spacer()

                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text("\(item.score)/100")
                                                .font(.subheadline.monospacedDigit().bold())
                                                .foregroundStyle(colorFor(item.dangerLevel))
                                            Text(item.dangerLevel.localizedName)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .onDelete { offsets in
                                let idsToDelete = offsets.map { sortedLocations[$0].id }
                                savedLocations.removeAll { idsToDelete.contains($0.id) }
                                SavedLocationStore.save(savedLocations)
                            }
                        } header: {
                            Text("危険度スコアが高い順に表示（タップで地図へ移動）")
                        }

                        Section("Pro 機能・地点レポート（PDF）") {
                            if purchaseManager.isProFeatureUnlocked {
                                if let pdfURL = pdfReportURL {
                                    ShareLink(item: pdfURL) {
                                        Label("地点危険度比較レポート（PDF）を共有", systemImage: "doc.richtext.fill")
                                            .font(.subheadline.bold())
                                    }
                                } else {
                                    Button {
                                        pdfReportURL = generateComparisonPDF()
                                    } label: {
                                        Label("地点危険度比較レポート（PDF）を作成", systemImage: "doc.badge.plus")
                                            .font(.subheadline.bold())
                                    }
                                }
                            } else {
                                Button {
                                    rewardErrorMessage = nil
                                    AdMobService.shared.presentRewardedAd(
                                        onRewardEarned: {
                                            purchaseManager.grantRewardedUnlock(hours: 24)
                                            pdfReportURL = generateComparisonPDF()
                                        },
                                        onFailed: {
                                            rewardErrorMessage = L10n.tr("現在動画広告を読み込めませんでした。時間をおいて再度お試しください。")
                                        }
                                    )
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Label("動画広告を見て24時間PDFレポートを解放", systemImage: "play.rectangle.fill")
                                            .font(.subheadline.bold())
                                        Text("通勤・通学路や引っ越し候補の比較表をPDFで保存・共有できます（Proプランでも利用可）")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .disabled(!isSafeForInterruptions)

                                if !isSafeForInterruptions {
                                    Text("走行中は動画広告を再生できません。安全な場所に停車してからお試しください。")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Button {
                                    isShowingPaywall = true
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("事故マップ Pro（年額プラン）")
                                                .font(.subheadline.bold())
                                            Text(
                                                purchaseManager.isAdsRemoved
                                                    ? "地点安全レポートPDF出力を常時解放"
                                                    : "広告非表示＋地点安全レポートPDF出力を常時解放"
                                            )
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if let proYearly = purchaseManager.proYearlyProduct {
                                            Text("\(proYearly.displayPrice)/年")
                                                .font(.subheadline.bold())
                                        }
                                    }
                                }
                            }

                            if let rewardErrorMessage {
                                Text(rewardErrorMessage)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }

                        if let insuranceURL = InsuranceAffiliateConfig.configuredURL() {
                            Section("自動車保険・運転リスク対策（PR）") {
                                Link(destination: insuranceURL) {
                                    HStack(spacing: 10) {
                                        Text("PR")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                                            .foregroundStyle(.orange)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("自動車保険の一括見積もり・補償見直し")
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.primary)
                                            Text("事故リスクの高いエリアを走る前に補償内容を確認できます")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.up.right.square")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }

                        Section {
                            Button(role: .destructive) {
                                isShowingFirstClearAlert = true
                            } label: {
                                Label("お気に入り地点をすべて削除", systemImage: "trash")
                            }
                        }

                        Section {
                            NativeAdCardView(isSafeForInterruptions: isSafeForInterruptions)
                                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                                .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .navigationTitle("お気に入り地点・危険度比較")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .alert("お気に入り地点をすべて削除しますか？", isPresented: $isShowingFirstClearAlert) {
                Button("いいえ", role: .cancel) {}
                Button("はい", role: .destructive) {
                    isShowingSecondClearAlert = true
                }
            } message: {
                Text("保存されているすべての地点データが削除されます。")
            }
            .alert("最終確認：本当にすべて削除しますか？", isPresented: $isShowingSecondClearAlert) {
                Button("いいえ", role: .cancel) {}
                Button("削除する", role: .destructive) {
                    savedLocations.removeAll()
                    SavedLocationStore.save(savedLocations)
                }
            } message: {
                Text("削除したお気に入り地点は元に戻せません。")
            }
            .sheet(isPresented: $isShowingPaywall) {
                PaywallSheet()
                    .presentationDetents([.large])
            }
        }
    }

    private func colorFor(_ level: DangerLevel) -> Color {
        level.displayColor
    }

    private func generateComparisonPDF() -> URL? {
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { context in
            context.beginPage()
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 18),
                .foregroundColor: UIColor.label
            ]
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 11),
                .foregroundColor: UIColor.darkGray
            ]
            let header = L10n.tr("事故マップ - お気に入り地点危険度比較レポート")
            header.draw(in: CGRect(x: 36, y: 36, width: 523, height: 28), withAttributes: titleAttrs)

            let dateText = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
            dateText.draw(in: CGRect(x: 36, y: 66, width: 523, height: 18), withAttributes: bodyAttrs)

            let footerTop: CGFloat = 786
            var y: CGFloat = 96
            for (index, item) in sortedLocations.enumerated() {
                let needed: CGFloat = item.radiusMeters <= 100 ? 38 : 20
                if y + needed > footerTop - 6 {
                    context.beginPage()
                    y = 40
                }
                let r = Int(item.radiusMeters)
                let radiusText = r >= 1000 ? "\(r / 1000)km" : "\(r)m"
                let countText = String(
                    format: L10n.tr("半径%@・人身%d件（死亡%d件）"),
                    radiusText,
                    item.totalAccidents,
                    item.fatalAccidents
                )
                let line = "\(index + 1). \(item.name)  |  \(item.score)/100 (\(item.dangerLevel.localizedName))  |  \(countText)"
                line.draw(in: CGRect(x: 36, y: y, width: 523, height: 22), withAttributes: bodyAttrs)
                y += 20
                if item.radiusMeters <= 100 {
                    L10n.tr("※スコアは半径300m圏の事故密度で算出")
                        .draw(in: CGRect(x: 48, y: y, width: 511, height: 16), withAttributes: bodyAttrs)
                    y += 18
                }
            }
            let disclaimer = L10n.tr("※本アプリは警察庁が公開しているオープンデータを加工して作成した独自の民間アプリであり、警察庁・政府機関・自治体等を代表するものではなく提携関係もありません。")
            disclaimer.draw(in: CGRect(x: 36, y: 786, width: 523, height: 44), withAttributes: bodyAttrs)
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TrafficSafetyReport.pdf")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            AppLogger.logError(AppLogger.data, context: "PDF レポート書き出しエラー", error: error)
            return nil
        }
    }
}

