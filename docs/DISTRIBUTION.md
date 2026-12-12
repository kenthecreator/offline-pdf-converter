# PDF Workset (v6.0) の配布

公開先は [GitHub Releases](https://github.com/kenthecreator/pdf-workset/releases/latest) と [公式ダウンロードページ](https://kenthecreator.github.io/pdf-workset/) です。

| 対応端末 | 公開ZIP | 同梱アプリ |
| --- | --- | --- |
| macOS Apple Silicon | PDF.Workset.v6.0-macOS-arm64.zip | PDF Workset (v6.0).app |
| Windows 10（1903以降）／11 x64 | PDF.Workset.v6.0-Windows-x64.zip | PDF Workset (v6.0).exe |

両版に.NET、OCRエンジンと認識モデルを同梱します。Mac版はad-hoc署名、未公証です。Windows版は未署名の単体exeで、必要なVisual C++ DLLを内蔵します。初回は内蔵ファイルの展開に一時フォルダーへの書き込みが必要です。

## 各OSでの作成・確認

```sh
python3 scripts/build-paddle-edition.py --target mac
python3 scripts/verify-v6.0-release.py --archives dist/paddle-edition --target macOS-arm64
```

Windowsでの作成は [Windows用単体exeのビルド手順](BUILD_WINDOWS.md) を参照してください。

`Verify and prepare v6.0` はWindows Server 2022とmacOSで各配布ZIPを作成し、Windows Server 2025で同じWindows ZIPを再検証します。両Windows環境では対象exeのネットワークを遮断します。

## 公開済みZIPの取得と照合

[正式リリース](https://github.com/kenthecreator/pdf-workset/releases/tag/v6.0-workset) のZIPと同名の .sha256.txt を空のフォルダに取得します。

```sh
gh release download v6.0-workset --repo kenthecreator/pdf-workset --pattern 'PDF.Workset.v6.0-*.zip*'
shasum -a 256 -c PDF.Workset.v6.0-*.zip.sha256.txt
```

Windowsでは Get-FileHash -Algorithm SHA256 で各ZIPを計算し、対応する .sha256.txt と照合します。両OSとも一致を確認してから展開してください。

## Preview統合版の検証

検証専用ブランチで release-v6.0.yml を workflow_dispatch から実行し、prepare_draft は false にします。実行結果はコミットと実行IDで区別します。公開済みの v6.0-workset は再利用せず、次回公開時は新しいタグとリンク先を設定してください。公開時の手順は[公開コミットの記録](https://github.com/kenthecreator/pdf-workset/blob/v6.0-workset/docs/DISTRIBUTION.md)を参照してください。
