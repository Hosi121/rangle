# 審査用の読み取り専用デモ
Flutterフィードを `/demo/`、元の広州プレイヤーを `/demo/shot-replay/index.html` に配信する。観客が作った視点や切り抜きはURLに含まれる。公式アプリのGoバックエンドや生成サービスの起動は個別に管理する。

1. apps/web/viewer で npm ci と npm run build を実行し、apps/web で Flutter の依存関係を取得する。
2. apps/web で flutter build web --release --no-web-resources-cdn --dart-define=RANGLE_EXHIBIT_PASS_PLAYER=true を実行する。
3. [プレイヤーの配置手順](../../scripts/README-jury-player.md) に従い、公開用素材だけを空のディレクトリに生成する。
4. リポジトリのルートからパッケージを作成する。

~~~sh
python deploy/jury-site/package.py --flutter apps/web/build/web --player /path/to/staged-player --court /path/to/court.mp4 --aligned /path/to/aligned.mp4 --output /path/to/local-package --ends 2026-12-14T00:00:00+09:00
~~~

upload.json はローカルで使う素材一覧。各ファイルのバイト列を SHA-256 のキーで非公開バケットに格納する。同じキーは同じ内容なので再利用できる。公開用 Worker は生成した index.js で、R2 のバインディング名は BUCKET。Sites では Worker を dist/server/index.js に配置する。公開終了後は素材を含む全パスが HTTP 410 を返す。
