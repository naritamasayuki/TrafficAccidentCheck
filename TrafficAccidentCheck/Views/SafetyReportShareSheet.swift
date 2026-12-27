import CoreLocation
import SwiftUI

/// 周辺安全診断結果をSNSシェア用の1枚カード画像として生成・共有するシート。
struct SafetyReportShareSheet: View {
    let locationTitle: String
    let assessment: AreaDangerAssessment
    let periodLabel: String

    @Environment(\.dismiss) private var dismiss
    @State private var renderedImage: UIImage?

    private static let appStoreShareURL = "https://apps.apple.com/app/id6837464032?ct=share_card&mt=8"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    shareCardContent
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)

                    if let image = renderedImage {
                        let swiftUIImage = Image(uiImage: image)
                        ShareLink(
                            item: swiftUIImage,
                            message: Text(L10n.format("事故マップで確認 %@", Self.appStoreShareURL)),
                            preview: SharePreview(
                                L10n.format("交通安全診断: %@", locationTitle),
                                image: swiftUIImage
                            )
                        ) {
                            Label("この診断カードを画像でシェアする", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        ProgressView("シェア画像を生成中...")
                    }

                    Text("※ LINE・X・Instagram やご家族への通学路・引っ越し先の共有にご活用ください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
            .navigationTitle("診断カードをシェア")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task {
                renderShareImage()
            }
        }
    }

    private var accentColor: Color {
        assessment.level.displayColor
    }

    private var radiusText: String {
        let r = Int(assessment.radiusMeters)
        return r >= 1000 ? "\(r / 1000)km" : "\(r)m"
    }

    private var shareCardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("事故マップ - 交通安全診断", systemImage: "shield.lefthalf.filled")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(periodLabel)
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.2), in: Capsule())
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(locationTitle)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(assessment.radiusMeters < DangerAnalyzer.minimumEffectiveRadiusMeters
                     ? L10n.format("半径%@以内の危険度診断（スコアは半径%dm圏で算出）", radiusText, Int(DangerAnalyzer.minimumEffectiveRadiusMeters))
                     : L10n.format("半径%@以内の危険度診断", radiusText))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("危険度ランク")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.8))
                    Text(assessment.level.localizedName)
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("リスクスコア")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.8))
                    Text("\(assessment.score) / 100")
                        .font(.title2.monospacedDigit().bold())
                        .foregroundStyle(.white)
                }
            }
            .padding(12)
            .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                statTile(title: "人身事故", value: "\(assessment.totalAccidents)")
                statTile(title: "死亡事故", value: "\(assessment.fatalAccidents)")
                statTile(title: "夜間割合", value: "\(Int((assessment.nightAccidentRatio * 100).rounded()))%")
            }

            VStack(alignment: .leading, spacing: 4) {
                Label(assessment.currentTimeSlotLabel, systemImage: "clock.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                Text(assessment.currentTimeSlotAdvice)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text("出典: 警察庁 交通事故統計オープンデータ（加工して作成）")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(18)
        .frame(width: 340)
        .background(
            LinearGradient(
                colors: [accentColor.opacity(0.92), Color.black.opacity(0.88)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private func statTile(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(LocalizedStringKey(title))
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))
            Text(value)
                .font(.headline.monospacedDigit().bold())
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @MainActor
    private func renderShareImage() {
        let renderer = ImageRenderer(content: shareCardContent)
        renderer.scale = 3.0
        renderedImage = renderer.uiImage
    }
}

