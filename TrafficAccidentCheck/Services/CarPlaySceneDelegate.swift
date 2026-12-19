#if canImport(CarPlay)
import CarPlay
import CoreLocation
import Foundation

/// CarPlay（Driving Task カテゴリ）向けのシーンデリゲート。
/// Apple から CarPlay Driving Task エンタイトルメント承認後、Info.plist の SceneManifest に登録することで有効化されます。
/// 運転中の安全性に配慮し、広告は一切表示せず「最寄りの事故多発地点・危険度概要」のみを簡潔に案内します。
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        let item = CPInformationItem(
            title: L10n.tr("事故マップ - 安全運転サポート"),
            detail: L10n.tr("事故多発地点への接近時に音声アナウンスでお知らせします。")
        )
        let template = CPInformationTemplate(
            title: L10n.tr("事故マップ"),
            layout: .leading,
            items: [item],
            actions: []
        )
        interfaceController.setRootTemplate(template, animated: true, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
    }
}
#endif
