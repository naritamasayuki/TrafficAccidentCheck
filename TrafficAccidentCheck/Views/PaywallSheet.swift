import SwiftUI

/// アプリ内課金（広告非表示・事故マップ Pro 年額）専用の購入シート。
/// メイン画面から 1 タップでアクセスでき、審査・ユーザーの双方でプランを分かりやすく確認できる。
struct PaywallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var purchaseManager = StorePurchaseManager.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "crown.fill")
                                .font(.title2)
                                .foregroundStyle(.orange)
                            Text("事故マップ プレミアム")
                                .font(.title3.bold())
                        }
                        Text("事故マップ・危険度診断・接近音声警告の基本安全機能はすべて無料です。広告を消したい場合や、比較PDFレポートを常時出力したい場合にアップグレードできます。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("プラン選択") {
                    if purchaseManager.isProActive {
                        Label("事故マップ Pro ご利用中", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        if purchaseManager.isAdsRemoved {
                            Label("広告非表示オプション 購入済み", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                        } else if let removeAds = purchaseManager.removeAdsProduct {
                            Button {
                                Task { await purchaseManager.purchase(removeAds) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("広告を完全に非表示にする（買い切り）")
                                            .font(.subheadline.bold())
                                        Text("バナー・全画面広告を永久に非表示にします")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(removeAds.displayPrice)
                                        .font(.subheadline.bold())
                                }
                            }
                            .disabled(purchaseManager.isPurchasing)
                        }

                        if let proYearly = purchaseManager.proYearlyProduct {
                            Button {
                                Task { await purchaseManager.purchase(proYearly) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("事故マップ Pro（年額プラン）")
                                            .font(.subheadline.bold())
                                        Text(
                                            purchaseManager.isAdsRemoved
                                                ? "地点安全レポートPDF出力を常時解放"
                                                : "広告非表示＋地点安全レポートPDF出力"
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(proYearly.displayPrice)/年")
                                        .font(.subheadline.bold())
                                }
                            }
                            .disabled(purchaseManager.isPurchasing)
                        }

                        if (purchaseManager.isAdsRemoved || purchaseManager.removeAdsProduct == nil)
                            && purchaseManager.proYearlyProduct == nil {
                            Button {
                                Task { await purchaseManager.loadProducts() }
                            } label: {
                                Label(
                                    purchaseManager.isLoadingProducts ? "ストア情報を読み込み中..." : "有料プラン情報を再読み込み",
                                    systemImage: "arrow.clockwise"
                                )
                                .font(.subheadline)
                            }
                            .disabled(purchaseManager.isLoadingProducts)
                        }
                    }

                    Button {
                        Task { await purchaseManager.restorePurchases() }
                    } label: {
                        Label("購入履歴を復元する", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline)
                    }
                    .disabled(purchaseManager.isPurchasing)

                    if let error = purchaseManager.errorMessage {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Text("Pro年額プランは購入確認時にApple IDへ請求され、現在の期間終了の24時間前までに自動更新をオフにしない限り自動更新されます。購入後はApp Storeのアカウント設定から管理・解約できます。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        if let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") {
                            Link("利用規約（EULA）", destination: termsURL)
                                .font(.caption2)
                        }
                        if let privacyURL = URL(string: "https://naritamasayuki.github.io/TrafficAccidentCheck/privacy-policy.html") {
                            Link("プライバシーポリシー", destination: privacyURL)
                                .font(.caption2)
                        }
                    }
                }
            }
            .navigationTitle("Pro・広告非表示")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task {
                if purchaseManager.removeAdsProduct == nil || purchaseManager.proYearlyProduct == nil {
                    await purchaseManager.loadProducts()
                }
            }
        }
    }
}
