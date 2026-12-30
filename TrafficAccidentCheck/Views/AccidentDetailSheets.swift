import CoreLocation
import MapKit
import SwiftUI

/// 公式交通事故レコード（警察庁オープンデータ）の詳細表示シート。
struct AccidentDetailSheet: View {
    let record: AccidentRecord
    var isSafeForInterruptions: Bool = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: record.isFatal ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(record.isFatal ? .red : .orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.summaryTitle)
                                .font(.headline)
                            Text(record.formattedDateTime)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    HStack {
                        Label("死者数: \(record.deaths)名", systemImage: "person.fill.xmark")
                            .foregroundStyle(record.deaths > 0 ? .red : .secondary)
                        Spacer()
                        Label("負傷者数: \(record.injuries)名", systemImage: "bandage.fill")
                            .foregroundStyle(.orange)
                    }
                    .font(.subheadline.bold())
                } header: {
                    Text("事故概要（公式統計データ）")
                }

                Section("発生時の道路・気象状況") {
                    detailRow(
                        label: "都道府県",
                        value: AccidentCodebook.prefectureName(for: record.prefectureCode),
                        icon: "mappin.and.ellipse"
                    )
                    detailRow(
                        label: "昼夜区分",
                        value: AccidentCodebook.dayNightName(for: record.dayNightCode),
                        icon: record.isNighttime ? "moon.stars.fill" : "sun.max.fill"
                    )
                    detailRow(
                        label: "天候",
                        value: AccidentCodebook.weatherName(for: record.weatherCode),
                        icon: AccidentCodebook.weatherSymbol(for: record.weatherCode)
                    )
                    detailRow(
                        label: "路面状態",
                        value: AccidentCodebook.roadSurfaceName(for: record.roadSurfaceCode),
                        icon: "road.lanes"
                    )
                    detailRow(
                        label: "道路形状",
                        value: AccidentCodebook.roadShapeName(for: record.roadShapeCode),
                        icon: "arrow.triangle.branch"
                    )
                    detailRow(
                        label: "信号機",
                        value: AccidentCodebook.signalName(for: record.signalCode),
                        icon: "light.beacon.max.fill"
                    )
                }

                Section("当事者情報") {
                    let partyAInfo = "\(AccidentCodebook.partyTypeName(for: record.partyACode)) / "
                        + "\(AccidentCodebook.ageGroupName(for: record.ageACode))"
                        + "（\(AccidentCodebook.injuryDegreeName(for: record.injuryACode))）"
                    detailRow(
                        label: "当事者A（第一当事者）",
                        value: partyAInfo,
                        icon: "car.fill"
                    )
                    let partyBInfo = "\(AccidentCodebook.partyTypeName(for: record.partyBCode)) / "
                        + "\(AccidentCodebook.ageGroupName(for: record.ageBCode))"
                        + "（\(AccidentCodebook.injuryDegreeName(for: record.injuryBCode))）"
                    detailRow(
                        label: "当事者B（相手方）",
                        value: partyBInfo,
                        icon: "person.2.fill"
                    )
                }

                if !record.isFatal {
                    Section {
                        ForEach(SafetyGoodsRecommendation.recommended(for: record)) { item in
                            if let url = item.amazonSearchURL() {
                                SafetyGoodsLinkRow(item: item, url: url)
                            }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text("事故予防のおすすめ交通安全グッズ")
                            Text("PR")
                                .font(.caption2.bold())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.2))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        }
                    } footer: {
                        Text("※PR：Amazonのアソシエイトとして、当アプリは適格販売により収入を得ています。")
                    }
                }

                Section("位置・出典情報") {
                    detailRow(
                        label: "緯度・経度",
                        value: String(format: "北緯 %.5f°, 東経 %.5f°", record.latitude, record.longitude),
                        icon: "location.fill"
                    )
                    detailRow(
                        label: "データ出典",
                        value: L10n.format("警察庁 交通事故統計オープンデータ（%d年本票）", Int(record.year)),
                        icon: "checkmark.seal.fill"
                    )
                    if let npaURL = URL(
                        string: "https://www.npa.go.jp/publications/statistics/koutsuu/opendata/index_opendata.html"
                    ) {
                        Link(destination: npaURL) {
                            Label("警察庁 オープンデータ公開ページを開く", systemImage: "link")
                                .font(.footnote.bold())
                        }
                    }
                    Text("※本アプリは警察庁が公開しているオープンデータを加工して作成した独自の民間アプリであり、警察庁・政府機関・自治体等を代表するものではなく提携関係もありません。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section {
                    NativeAdCardView(isSafeForInterruptions: isSafeForInterruptions)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("事故詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    private func detailRow(label: String, value: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .fontWeight(.medium)
        }
        .font(.subheadline)
    }
}

/// SNSおよびニュース速報（未確認情報）の詳細表示シート。
/// ユーザー要望に基づき、「出典: SNS（未確認情報）」を最上部に明確に表示する。
struct SNSReportDetailSheet: View {
    let report: SNSAccidentReport
    var onHideReport: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.bubble.fill")
                                .foregroundStyle(.white)
                            Text(report.sourceAttributionBadgeText)
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.purple, in: Capsule())

                        Text("この情報はSNSまたは速報フィードから自動抽出された未確認情報です。警察庁の公式統計データではありません。デマ・誤報や位置の誤差が含まれる可能性があります。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("抽出された投稿・速報内容") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(report.title)
                            .font(.headline)
                        if report.body != report.title {
                            Text(report.body)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    LabeledContent("推定場所", value: report.extractedLocation)
                    LabeledContent("推定分類", value: report.category)
                    LabeledContent("情報ソース", value: report.sourceName)
                    LabeledContent("取得・投稿日時", value: SNSAccidentService.relativeTimeText(for: report.postedAt))
                    LabeledContent(
                        "推定座標",
                        value: String(format: "%.4f, %.4f", report.latitude, report.longitude)
                    )
                }

                Section {
                    if let url = URL(string: report.sourceURL),
                       let scheme = url.scheme?.lowercased(),
                       scheme == "https" || scheme == "http" {
                        Button {
                            openURL(url)
                        } label: {
                            Label("元のSNS投稿・速報ページを開く", systemImage: "safari.fill")
                                .font(.subheadline.bold())
                        }
                    }

                    if let onHideReport {
                        Button(role: .destructive) {
                            onHideReport()
                            dismiss()
                        } label: {
                            Label("この未確認速報を誤報・不適切として非表示にする", systemImage: "eye.slash.fill")
                                .font(.subheadline)
                        }
                    }

                    Button {
                        if let reportURL = Self.buildReportMailURL(for: report) {
                            openURL(reportURL) { accepted in
                                if !accepted, let fallbackURL = URL(string: "https://naritamasayuki.github.io/TrafficAccidentCheck/feedback.html") {
                                    openURL(fallbackURL)
                                }
                            }
                        } else if let fallbackURL = URL(string: "https://naritamasayuki.github.io/TrafficAccidentCheck/feedback.html") {
                            openURL(fallbackURL)
                        }
                    } label: {
                        Label("この投稿の不適切・誤報を報告する", systemImage: "flag.fill")
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("SNS・速報詳細（未確認）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    private static func buildReportMailURL(for report: SNSAccidentReport) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "doronko.narunaru@gmail.com"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "[不適切・誤報投稿の報告] \(report.id)"),
            URLQueryItem(name: "body", value: "出典: \(report.sourceName)\nURL: \(report.sourceURL)\n報告理由: ")
        ]
        return components.url
    }
}

