import SwiftUI

/// 初回起動時にアプリの価値・データ出典・位置情報の利用目的を説明するオンボーディング画面。
struct OnboardingSheet: View {
    let latestYear: Int
    let onStart: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 12) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 56))
                            .foregroundStyle(.teal)
                        Text("事故マップへようこそ")
                            .font(.title2.bold())
                        Text("警察庁の交通事故統計オープンデータをもとに、身近な交差点や通学路の危険度を確認できる安全サポートアプリです。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        featureRow(
                            icon: "mappin.and.ellipse",
                            color: .red,
                            title: "過去の事故地点と多発ゾーンを可視化",
                            description: "死亡・重傷などの事故を色分け表示し、半径150m圏の多発エリアを強調します。"
                        )
                        featureRow(
                            icon: "speaker.wave.2.fill",
                            color: .teal,
                            title: "接近時の音声アナウンス（無料）",
                            description: "事故多発地点に近づくと音声と通知でお知らせします。安全警報機能はすべて無料です。"
                        )
                        featureRow(
                            icon: "lock.shield.fill",
                            color: .blue,
                            title: "位置情報は端末内のみで処理",
                            description: "現在地の危険度算出と接近案内にのみ使用し、外部サーバーへ送信・保存しません。"
                        )
                    }
                    .padding()
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(24)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button(action: onStart) {
                        Text("はじめる（位置情報の設定へ）")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)

                    Text(
                        String(
                            format: L10n.tr("出典：警察庁 交通事故統計オープンデータ（〜%d年）\n※本アプリは独自の民間アプリであり、公的機関を代表するものではありません。"),
                            latestYear
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .background(.bar)
            }
            .navigationBarHidden(true)
        }
        .interactiveDismissDisabled()
    }

    private func featureRow(icon: String, color: Color, title: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(.subheadline.bold())
                Text(LocalizedStringKey(description))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
