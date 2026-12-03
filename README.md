# MindBoard

黒板に参照画像（図・式）を半透明で重ねて表示し、教員が**本物のチョークでなぞって板書できる**ようにする Apple Vision Pro（visionOS）アプリです。

高校の物理教員が、授業で毎時間描く力学・波・電場や回路の図を、生徒に背を向ける時間を減らしながら正確に描くために試作しました。

> 現在、このプロトタイプをもとに、光学シースルー型の XREAL AURA（Android XR）向けに移植・発展させる計画を進めています（[今後の計画](#今後の計画xreal-aura-への移植)）。

## デモ動画

[![MindBoard デモ動画](https://img.youtube.com/vi/dzO_H7G5nZU/hqdefault.jpg)](https://youtu.be/dzO_H7G5nZU)

https://youtu.be/dzO_H7G5nZU（Vision Pro の画面収録）

## 主な機能

| 機能 | 内容 |
|---|---|
| 画像ライブラリ | 写真から図を取り込み、アプリ内に保存（`Documents/MindBoardImages/`）。不要な画像は右上のゴミ箱ボタン、または画像の長押しメニューから削除（確認つき） |
| 黒板にスナップ | ARKit で垂直面（黒板）を検出し、画像を壁面にぴったり沿わせて**常に正立**させて貼り付ける |
| 濃さの調整 | 下書きの濃さをスライダーで変更（チョークの線と見比べやすく） |
| 左手で濃さを変える | 固定モード中、左手の親指と人差し指をつまんだまま上下に動かすと濃さが変わる（チョークを持ったまま調整できる） |
| 位置・大きさ・回転の調整 | 見てつまむ操作で移動・拡大縮小・回転 |
| 傾きを固定 | 回転を左右・上下の向きだけにし、画像を常に正立させる（黒板に貼るときは傾ける必要がほとんどないため、既定でオン） |
| 固定モード | 位置を決めたら画像をジェスチャーの対象から外す（下記） |

### 固定モードを追加した理由

試作中、**チョークを握る指の形を Vision Pro が「画像をつまんだ」と解釈し、表示中の図が動いてしまう**不具合が起きました。そこで、位置を決めたら画像から `InputTargetComponent` を外し、つまむ操作に反応しないようにする固定モードを追加しました。

## 実装のポイント

- **Scene 構成**: `WindowGroup`（画像ライブラリと操作パネル）と `ImmersiveSpace(.mixed)`（RealityKit + ARKit）を、`@Observable` な `AppModel` で共有しています。ウインドウ側からは `AppModel` のフラグを書き換え、ImmersiveView 側が `.onChange` で受け取る一方向のデータフローです。
- **平面検出**: `PlaneDetectionProvider(alignments: [.vertical])` と `WorldTrackingProvider` を同じ `ARKitSession` で動かしています。
- **向き補正**: ARKit がどの軸を平面の法線として返すかは環境によって不安定なため、次の手順で向きを決めています。
  1. 平面アンカーのローカル3軸をワールド座標に変換する
  2. 「ユーザーへの方向ベクトル」との内積の絶対値が最大の軸を法線とみなす
  3. ユーザーと逆を向いていれば反転する
  4. ワールドの上方向を壁面に投影し、画像を常に正立させる

## 動かし方

- 必要なもの: Xcode（visionOS SDK 26.4 以降）、Apple Vision Pro 実機
- `MindBoard.xcodeproj` を開き、Vision Pro を選んで実行します。
- **visionOS シミュレータでは平面検出が動かない**ため、黒板へのスナップは実機でのみ確認できます。
- 実機で動かすときは、Signing の Team と Bundle Identifier を自分のものに変更してください。

シミュレータ向けのビルド確認:

```sh
xcodebuild -project MindBoard.xcodeproj -scheme MindBoard \
  -destination 'generic/platform=visionOS Simulator' \
  -configuration Debug build
```

## Vision Pro で分かったこと

実際の授業で使うことを目指しましたが、次の理由から授業での運用には至りませんでした。

- 50分の授業でかぶり続けるには重い
- 毎時間、教室へ持って行くには大きく重い
- 授業で使うには機材が大きく、生徒も違和感をもつ

## 今後の計画（XREAL AURA への移植）

軽くて光学シースルーの XREAL AURA（Android XR）に移植し、次の機能を加える予定です。

- 自作の物理問題データベースから、図と解答の手順を書き出して読み込む
- 解答の手順を、手の操作で1ステップずつ表示する
- 黒板の上で指定した cm どおりの**原寸表示**
- 視界の端に、授業の残り時間と板書の進み具合を表示する
