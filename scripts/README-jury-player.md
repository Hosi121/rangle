# 広州のシュート回り込みプレイヤー

公開入口は `/demo/shot-replay/index.html`。`shot-orbit.html` と同じHTMLを置くため、`#frame=205&view=12` などの共有リンクはそのまま使えます。`shot-study.html` からは `/demo/` のフィードに戻ります。

## 素材を用意する

公開可能な VRU Basketball Guangzhou ベースの素材一式を取得し、書き出し元のファイル名と階層を維持します。撮影素材は AVS-VRU / Jiahao Wu ほかの CC BY 4.0 で、プレイヤーと書き出し用HTMLには出典と RANGLE による再構成を表示します。

| 指定 | 必要な素材 |
| --- | --- |
| `--media-source` | `shot-native-views.mp4`、`shot-originals/`、`shot-angle-motion/`、`shot-orbits/`、`shot-lite/`、`shot-previews/` |
| `--outputs` | `RANGLE-広州シュート軌道補正.mp4`、`RANGLE-8p20-3カメラ位置補正-41視点.mp4` |

`shot-orbits/` はフレーム178〜213（205を除く）、`shot-angle-motion/` は視点1〜39、`shot-lite/` は `time-178.mp4`〜`time-213.mp4`（205を除く）と `view-0.mp4`〜`view-40.mp4`。`shot-previews/` は指定時刻ごとの AVIF と WebP（205を除く）、`shot-originals/` はカメラ20・30それぞれの全時刻の WebP、`cam-20.mp4`、`cam-30.mp4`、`model-20.mp4`、`model-30.mp4` を使います。フレーム205の動画とプレビューは位置補正版の1080p映像から生成します。

## 配置用ファイルを生成する

Python 3.11以降と、libx264、libaom-av1、libwebp を含む FFmpeg が必要です。`--ffmpeg` で場所を指定できます。PATH に FFmpeg がなければ Python パッケージ `imageio-ffmpeg` を使用します。

```sh
python scripts/stage-jury-player.py ../stage/demo/shot-replay --media-source ../assets/shot --outputs ../assets/outputs --manifest ../stage/jury-player-manifest.json
```

生成先は `/demo/shot-replay/` として HTTPS 配信します。動画への `HEAD` とバイト範囲リクエストを配信先で有効にしてください。HTMLだけを更新するときは同じコマンドに `--html-only` を追加します。マニフェストは公開先の外で照合に使います。
