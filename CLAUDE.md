# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## プロジェクト概要

MindBoardは、黒板に参照画像(人体図など)を半透明オーバーレイ表示してチョークでなぞれるようにするvisionOSアプリ。Vision Pro実機向け。

## ビルド・実行

シミュレータ向けビルド(コンパイル確認用):

```sh
xcodebuild -project MindBoard.xcodeproj -scheme MindBoard \
  -destination 'generic/platform=visionOS Simulator' \
  -configuration Debug build
```

`xcode-select` がCommandLineToolsを指している環境では `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` を頭に付ける。エラー切り分け時は `2>&1 | grep -E "(error:|BUILD )" | tail -10` でログを絞る。

実機デプロイはXcode GUIから(Vision Pro実機を選んで ▶ )。**visionOSシミュレータでは平面検出が動作しない**ため、スナップ機能のテストには実機必須。

テストターゲットは未設定。

## アーキテクチャ

### Scene構成 (`MindBoardApp.swift`)

- `WindowGroup` → `ContentView`: 画像ライブラリ + ornamentコントロール
- `ImmersiveSpace(.mixed)` → `ImmersiveView`: RealityKit + ARKit

両Scene間で同一の `@Observable AppModel` を `@Environment` 経由で共有。

### Window ↔ ImmersiveSpace の通信パターン

ContentView(ornamentボタン)からImmersiveView(Entity実体)への命令は、**AppModelのフラグを書き換えてImmersiveView側で `.onChange` を観測**する片方向データフローで実装している:

- `pendingSnap: Bool` — スナップ実行のワンショット指令(ImmersiveViewが消費後に自分でfalseに戻す)
- `isLocked: Bool` — `InputTargetComponent` の付け外しに反映
- `overlayOpacity: Float` — `OpacityComponent` 更新（範囲は `AppModel.opacityRange`。スライダーと左手の操作で共通）
- `isRollLocked: Bool` — 回転ジェスチャから傾き（画像の面内の回転）を取り除く
- `selectedImageID` — `.task(id:)` でテクスチャ再構築

新機能を足すときも原則この方式に従う(Window側にEntity参照を持たせない)。

### `ImageLibrary` (`AppModel.swift` 内)

`Documents/MindBoardImages/` に `UUID.{png,jpg,heic}` で保存。マジックバイトで拡張子判別。DB不要、`FileManager` のみで完結。

### ARKit統合 (`ImmersiveView.runPlaneDetection`)

`PlaneDetectionProvider(alignments: [.vertical])` と `WorldTrackingProvider` を同一 `ARKitSession` で起動。検出した平面は `AppModel.detectedPlanes: [UUID: PlaneSnapshot]` に蓄積。SwiftUI `.task` 修飾子のキャンセルでセッションのライフサイクル管理。

### スナップ向き計算 (`ImmersiveView.snapToBestPlane`)

**ARKitがどの軸を平面法線として返すかはSDK/機種依存で不安定**なため、以下のアルゴリズムで耐性を持たせている:

1. 平面アンカーのローカル3軸(`+X/+Y/+Z`)をワールド変換
2. そのうち「ユーザ方向ベクトルとの内積の絶対値が最大の軸」を法線と判定(法線は必ず壁面と垂直 = ユーザ方向と最も平行)
3. ユーザの逆側を向いていたら反転
4. ワールドの上方向を壁面に投影 → 画像を常に正立にする

過去の失敗パターン: anchorのrotationを直接適用すると画像が壁に90度刺さる/裏向きで消える。座標系規約に依存しないこの三段構えに必ず留めること。

### ジェスチャの座標系補正 (`ImmersiveView.rotateGesture`)

`RotateGesture3D` の `axis` は X と Z をシーン空間と反転して返す(visionOS仕様)。`-x, y, -z` の符号反転を入れている。これを外すと回転が逆向きに感じる。

### 固定モード

`isLocked == true` のとき `InputTargetComponent` をエンティティから除去する。これにより look+pinch ジェスチャの対象から外れる。ユーザがチョークを握ったときのピンチ状指形で画像が動いてしまうのを防ぐ目的。

### 傾き固定 (`isRollLocked`)

回転ジェスチャの結果から、法線（ローカル +Z）は残して上方向をワールド上方向の投影にそろえる（`ImmersiveView.uprightOrientation`、スナップと同じ基底の作り方）。法線が真上・真下に近いときは nil を返し、向きを更新しない。

### 左手で濃さを変える (`ImmersiveView.runHandTracking`)

`HandTrackingProvider` を平面検出とは別の `ARKitSession` で動かす（手の許可が拒否されても平面検出は止まらない）。左手の親指先と人差し指先が 1.5cm 未満でつまみ開始、3.5cm 以上で終了（ヒステリシス）。つまんだ点の高さの変化 × `opacityPerMeter` で濃さを変える。**固定モードのときだけ有効**（固定していないと、画像を見ながら左手でつまむとシステムのドラッグで画像も動くため）。つまんでいる間、手の上に attachment の `OpacityHUD`（BillboardComponent）を出す。

## Info.plist 必須エントリ

- `NSPhotoLibraryUsageDescription` — PhotosPicker用
- `NSWorldSensingUsageDescription` — ARKit用(平面検出・ワールドトラッキング両方をカバー)
- `NSHandsTrackingUsageDescription` — 左手で濃さを変える操作用

許可拒否時は `runPlaneDetection` の catch でログ出力のみ。UI上はスナップボタンが永久にdisableのままになるので、それが症状。
