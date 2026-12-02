# Windows 11 + WSL2 から XNU カーネルをビルドする

Pixel 3（blueline）向け iOS 16 世代の XNU を GitHub Actions の macOS ランナーでコンパイルする手順です。Windows や WSL2 自体では Xcode の `iig`、macOS SDK、KDK を実行できません。カーネルのビルド成功は、端末上での iOS 起動成功を意味しません。この手順では端末への書き込みやデータ初期化は行いません。

## 現状と必要なもの

- GitHub アカウントと、このリポジトリの fork。fork の Actions が有効で、macOS ランナーの利用枠が必要です。
- 変更済みの `.github/workflows/xnu.yml` を含むブランチ。`workflow_dispatch` は設定済みです。
- `macos-15-intel` ランナーにインストール済みの **Xcode 16.4** を `DEVELOPER_DIR` で選択します。ワークフローは存在とバージョンを検査します。Apple ID や Xcode 配布ファイルを GitHub Secrets に入れる必要はありません。
- `blacktop/darwin-xnu-build`、`dipa-studio/ios-sweet`、`joranv1/ios-sailfish` のコミットはワークフローの `env` に固定されています。`MACOS_VERSION=13.5` はビルド対象の XNU 8796.141.3 を選ぶ指定であり、ランナーの macOS バージョンではありません。

2026 年 12 月時点で GitHub の `macos-14` イメージは廃止済みです。現行の [`macos-15` Intel イメージ一覧](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md)には Xcode 16.4 が載っています。将来のイメージ更新で消える可能性があるため、ワークフローは黙って別バージョンを使用せず、明示的に失敗します。

## Xcode 15.4 が使われていた理由

Xcode 16 の `iig` は生成する IOKit RPC コードで `IORPC.kernelContent` を参照します。一方、[XNU 8796.141.3 の `IORPC.h`](https://github.com/apple-oss-distributions/xnu/blob/xnu-8796.141.3/iokit/DriverKit/IORPC.h) の `struct IORPC` にはそのフィールドがありません。`ios-sweet` も [Xcode 16 の `iig` との非互換を記録](https://github.com/dipa-studio/ios-sweet/blob/main/NOTES.md)しています。したがって Xcode 15.4 は iOS 16 だから必須なのではなく、当時の `iig` とこの XNU ソースの構造体定義を揃えるために使われていました。

典型的なコンパイラ診断は `error: no member named 'kernelContent' in 'IORPC'` です。再現条件は XNU 8796 の元の `IORPC.h` を使い、Xcode 16 系 `iig` が生成した `rpc.kernelContent` の参照を C++ コンパイルすることです。型の不一致だけなら WSL で次のように再現できます。

```sh
printf 'struct IORPC {}; int main() { IORPC rpc; return rpc.kernelContent != nullptr; }\n' | clang++ -x c++ -fsyntax-only -
```

この診断は [Xcode 16.4 の実ビルド](https://github.com/sora1126/pixel3-ios/actions/runs/46868077451)でも `DriverKit/OSObject.iig.cpp:277:30` に発生しました。初回の互換パッチは `iokit/DriverKit/IORPC.h` だけを変更していたため、カーネルのコンパイルが参照する `iokit/IOKit/IORPC.h` にフィールドがありませんでした。

`xnu/patches/0099-xcode16-iorpc-kernel-content.patch` は `DriverKit` 側と `IOKit` 側の両方の `IORPC.h` に、[現行 XNU の定義](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/DriverKit/IORPC.h)と同じ `#ifdef KERNEL` のフィールドを末尾に追加します。既存の blueline / ios-sweet パッチを削除しません。Xcode 16.4 による全体のコンパイルと実行時の RPC 動作は、再実行の結果を確認してください。

## fork での実行

1. GitHub でこのリポジトリを fork し、fork の **Actions** タブでワークフローを有効にします。新しいブランチで修正した場合は、そのブランチを fork に push します。ユーザーの承認なしに自動 push する手順ではありません。
2. fork の **Actions → xnu → Run workflow** を開き、修正を含むブランチを選びます。`kernel_config` は通常 `DEVELOPMENT` のままにして **Run workflow** を押します。メニューが見えないときは fork の既定ブランチに `workflow_dispatch` を含むワークフローが存在するか確認します。
3. 実行の **Build XNU**、**Verify kernel artifact** が成功したかを確認します。`xnu-kernel` Artifact が現れるのは両方成功した場合だけです。途中で失敗した場合は `xnu-build-log` の `xnu-toolchain.txt`、`build.log`、`patch-list.txt` を確認します。
4. 成功した実行のページ下部 **Artifacts → xnu-kernel** から ZIP をダウンロードします。展開後に `kernel.development.sweet` と `SHA256SUMS` を確認します。WSL では展開したディレクトリで `sha256sum -c SHA256SUMS` を実行できます。`RELEASE` / `DEBUG` を選んだ場合のファイル名はそれぞれ `kernel.release.sweet` / `kernel.debug.sweet` です。Artifact の保存期間は 14 日です。

GitHub CLI を WSL に導入済みなら、`gh auth login` 後、fork のチェックアウトで `gh workflow run xnu.yml --ref <ブランチ名> -f kernel_config=DEVELOPMENT` と実行できます。完了した run の ID は `gh run list --workflow xnu.yml` で確認し、`gh run download <run-id> -n xnu-kernel` で取得できます。Web UI の操作だけでも完結します。

## ローカルでの確認と失敗時の優先順

WSL で `bash -n tools/build-xnu.sh`、`git diff --check`、新規パッチの `git apply --check` を実行できます。Windows の Git がシェルファイルを CRLF でチェックアウトしていた場合は、WSL 側で LF に戻してから `bash -n` を実行します。`bash -n` は構文だけを検査し、XNU のコンパイルは行いません。

CI が失敗したら最初に `xnu-toolchain.txt` で Xcode 16.4 と `iig` のパスを確認し、次に `build.log` の最初のコンパイルエラーを調べます。`kernelContent` 以外のエラーが出た場合は、その診断に合わせて小さく修正します。Xcode 16 系で解消できない場合の正規な代替は、自分で管理する macOS 環境に Apple の正規配布元から Xcode 15.4 をインストールし、`DEVELOPER_DIR` を指定して `tools/build-xnu.sh` を実行することです。Apple 製ツールや KDK を Artifact に含めないでください。
