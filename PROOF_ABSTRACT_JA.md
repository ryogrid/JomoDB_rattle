# JomoDB_rattle 証明の全体像

この文書は、組み込みキーバリューストア
[JomoDB](https://github.com/ryogrid/JomoDB) を
[Rattle](https://github.com/anthropics/rattle) 言語へ移植した
JomoDB_rattle について、形式手法の前提知識がない読者にも分かる形で、
「何が証明できているのか」「何は証明できていないのか」
「証明はおおむねどういう筋道なのか」をまとめたものです。

あくまで平易な要約です。正確な主張はソースコード中の契約
（[`crates/jomodb/src/`](crates/jomodb/src/)、
[`crates/jomodb-cli/src/`](crates/jomodb-cli/src/)）と、
詳細な棚卸しである
[`docs/VERIFICATION.md`](docs/VERIFICATION.md) にあります。
食い違う場合はそちらが正です。

**現状について。** この文書は Tier B フェーズ1–3を含む
`master`（2026-12-21）の状態を述べています。証明作業は
継続中で、「Tier B」と呼ぶブランド再設計（第7節）は、
フェーズ0の変更と遷移 helper 群を含む単体で証明済みの代数に加え、
実行系への組み込みがフェーズ3（ブランド配管、セッション断片、
AuthMaster の begin／end と TxView バンドルの骨格）まで
入っています。フェーズ4–7は未実装です。作業が進むにつれて
この文書も更新し、主張は少しずつ強くなっていきます。
早い段階で出てくる用語を二つだけ先に説明します。
*pinning access* とは、キーにロックを取ってその値を観測または
設定する操作のことです（第4.4節）。
*Tier A / Tier B* は、現在の実行系について証明済みの主張の形
（Tier A）と、ブランドに基づく文字通りの形として構築中のもの
（Tier B）を区別する呼び方です。

- 証明作業の計画と進捗: [`TODO.md`](TODO.md)
- 証明済み／未証明の詳細な棚卸し:
  [`docs/VERIFICATION.md`](docs/VERIFICATION.md)
- 検証ビルド出力の記録:
  [`docs/verification-build-output.txt`](docs/verification-build-output.txt)
- 設計文書: [`design/`](design/)

---

## 1. ひとことで言うと

JomoDB_rattle は組み込み向けのキーバリューストアです。
4 KiB ページ、並行 B-link ツリー、書き込み先行ログ（WAL）、
厳密な二相ロック（SS2PL）と競合時の即時中断（No-Wait）、
そしてクラッシュ復旧を持ち、ディスク上の形式は元の C++ 版
JomoDB とバイト互換です。ライブラリとコマンドライン REPL は
契約付きの plain Rattle で書かれており、**すべての契約は
機械検証済みの証明で裏付けられています**。検証ビルド（第8節）は
未解決の証明目標なし、公理なし、`#[unconfined]` による免除を受けた関数はゼロで成功します。

平たく言えば、証明できているのは次のようなことです。
証明済みの入口から到達できる入力については、壊れたファイルを
含め、整数の溢れや範囲外アクセスは起こりません。
発行されるシステムコールは列挙された形のいずれかであり、
WAL への書き込みと同期がどこまでを覆うかには証明済みの
境界があります（正確な限定条件は第4.3節）。
公開 API 経由の pinning access では、観測された値が
「コミット済み」か「そのトランザクション自身のもの」かを
正確な来歴（provenance）で分類でき、キーが pin されている間は、
ステップ単位の不変条件により、競合するロック付与も他者の
来歴遷移も排除されます（範囲スキャンでのファントムは
ANSI REPEATABLE READ が許すとおり許容し、interleaving レベルの
文字通りの主張は第7節で扱います）。
ディスク上のコーデック、CRC、キー順序、ログ解析、
ページ不変条件、分割の計算は正しいことが証明されています。
ロールバック、スキャンの完全性、木全体の不変条件、
コミット済み状態へのクラッシュ復旧は、抽象モデル上で
証明されており、そのモデルと実コードの対応は現時点では
非形式です。この最後の限定や、その他いくつかの限定は
第7節に明記しています。正直な線引きも結果の一部です。

## 2. Rattle と AnTT の簡単な解説

登場する言語は二つです。役割分担を知っておくと読みやすくなります。

**Rattle** はプログラミング言語です。構造体、enum、trait、
`Mutex`、スレッドなど、見た目は Rust に似ていますが、
大きな違いが一つあります。算術や添字アクセスを実行時に
検査しないのです。その代わり、溢れや範囲外、ゼロ除算が
起こり得る操作はすべて**証明義務**になります。
コンパイラのデフォルト戦術か、手書きの補題のどちらかが
「起こらない」ことを証明しなければ、検証ビルドは失敗します。
関数には**契約**を付けられます。`requires` は呼び出し側が
満たすべき条件、`ensures` は戻る時点で関数が保証する条件です。
属性は保証をさらに具体化します。`#[total]` は「panic せず、
スレッドが飢餓状態に陥らない限り必ず終了する」という意味で、
`#[unconfined]` は「任意の I/O をしてよく、何も約束しない」
という意味ですが、このコードベースのライブラリと CLI では
どこにも使われていません。型には **ghost** フィールドや
不変条件を持たせることもできます。証明の中にだけ存在し、
実行時コストはゼロで、契約が状態について語れるようにする
仕組みです。例えば「このロックエントリの保持者リストに
同じトランザクションが二度現れることはない」といった具合です。

**AnTT** は証明支援系で、Agda や Lean の仲間です。
契約で使う語彙の定義（各クレート脇の `specs/`）、
ループ不変条件や補題（`proofs/`）、そして抽象モデルに
ついて帰納法で証明するいくつかの定理は、ここに置かれます。
イメージとしては、Rattle のコードが「プログラムが何をするか」、
契約が「何を約束するか」を述べ、AnTT が「約束が成り立つこと」を
検査します。契約が偽であれば、ビルドは警告で済ませずに
拒否し、その時点で使える事実とともに未証明の目標を表示します。
後述するバグのいくつかは、まさにその形で見つかりました。

早い段階で述べておくべき帰結が一つあります。素の `Mutex` は、
契約から見えるモデルが自明なものしか持ちません。ロック取得を
またいで合成できる契約の中では、中身を特定できないのです。
（中に入っている型自体は ghost 不変条件を持てるので、
後述するロックエントリやログ状態のステップ単位の事実は
そこから得られます。）データベースの本質的な状態の多く
（ロック表、バッファプールのフレーム、ツリーページ）は
ミューテックスや読み書きロックの内側にあるため、
自然言語では簡単に述べられる主張——「木全体が各キーをその値に
写している」など——を、実コード上の契約としてはまだ
述べられません。そういう場合、このプロジェクトでは
述べられる最も強い主張を証明し、対応する主張を AnTT の
抽象モデル上で証明し、その差を文書化しています。
その差を閉じるのが第7節の Tier B 作業です。

## 3. データベースの概要

| 部品 | 役割 |
|---|---|
| ページ／バッファプール | 4 KiB ページ、Clock 方式の追い出し、フレーム単位のラッチ |
| B-link ツリー | キーの探索・挿入・削除・範囲スキャン。右リンクにより分割中でも横へ移動して探索できる |
| WAL | ページを書き戻す前に変更をログへ書く。復旧ではコミット済みをやり直し、敗者を巻き戻す |
| トランザクション／ロック | キー単位の共有／排他ロックをトランザクション終了まで保持（SS2PL）。競合した場合は要求したトランザクションが即座に中断する（No-Wait） |
| 復旧 | オープン時にログを解析し、最後のチェックポイントからやり直し、未コミットを巻き戻す。ページが壊れていれば WAL から作り直す |

ファイル形式は C++ 原典とバイト互換で、双方向のテストで
確認しています（各実装が相手のファイルを開き、書き、
クラッシュし、復旧する）。この互換性は*テスト済み*であって
証明済みではありません（第7節）。
IO claim の導入で必要になった挙動変更が二つあります。
`Drop` は I/O を行いません（明示的な rollback／shutdown が
claim の対象経路で、最後のハンドルを落とすことは
クラッシュと等価です）。また REPL はデフォルトで
プロンプトを表示し、`--no-prompt` で抑制します。
`is_terminal` には claim 可能な形がないためです。

## 4. 証明済みの内容（分野別）

### 4.1 安全性：未定義動作は起こらない

最も規模が大きく、最も均質な部分です。証明済みの入口と
その前提条件から到達できるすべての入力——壊れた
ディスク上のページ、途中で切れた WAL の末尾、
極端に長い引数——について、ライブラリと CLI は
整数のオーバーフロー／アンダーフローを起こさず、スライス、ベクタ、
ページイメージ、スロット配列の範囲外アクセスをせず、
ゼロ除算や不正なシフトもしません。そういう事態が
起こり得る箇所では、コードが明示的に検査して
エラー（`Corrupt`、`ValueTooLarge` など）を返します。
証明が要求したからこそ存在する検査もいくつかあります。
LSN、トランザクション ID、ページ数の増加は、
回り込まずに失敗する検査付き加算になっており、
バッファプールのフレーム添字は、ロック再取得を
またいで信頼せず、再検証されます。

`#[total]` と印付けされた関数は、さらに panic せず、
必ず終了します（スレッドの飢餓がない限り）。
純粋な計算の中核——ページアクセサ、CRC-32C、
ログレコードの符号化／復号ヘルパー、キー比較、
分割位置の選択、エラー生成——がこれに当たります。
ロック待ちや I/O をするものは total ではなく、
契約もそのように述べています。

*証明の筋道:* 大部分は自動です。ループ不変条件さえ
与えれば、算術と添字の目標はデフォルト戦術が処理します。
人手の作業は、その不変条件を書くことと、上記の防御的検査を
加えることでした。詳細は
[`docs/VERIFICATION.md`](docs/VERIFICATION.md) 第1節。

### 4.2 公開 API は約束を守る

公開 API の契約は、悪い入力を禁止する前提条件ではなく、
呼び出し側が頼ってよいこととして `ensures` の形で
述べられています。つまり呼び出し側の規律は仮定しません。

- `put` は、空のキー、1024 バイト超のキー、
  4025 バイト超の値では決して成功しません。
  `get` と `delete_` も空または長すぎるキーを拒否し、
  `scan_range` は長すぎる境界を拒否します
  （空の境界は合法です）。`frame_count = 0` での
  オープンも決して成功しません。
- 新しいトランザクションは `Active` です。内部の
  中断遷移は、成功すれば pending-undo の再試行経路を
  含め `Aborted` にし、コミット済みトランザクションの
  中断は黙って成功せずエラーになります。
  （公開 `Tx::rollback`／`commit` のフェーズに関する
  ensures はまだ書かれていません。内部遷移は証明済みです。）
  この条項は最初に書いた時点では偽でした。条項に合わせて
  コードを直したのであって、その逆ではありません。
  証明の過程が実際の食い違いを捕らえた良い例です。
- エラー生成は主張どおりの種別を作り、関係ない箇所に
  OS エラーを付けず、エラー名は空ではありません。

より細かいエラー発生後もトランザクションが存続できるかの一覧（どのエラーでトランザクションが
使い続けられ、どれで中断するか、`DbClosed` の優先順位）は
実装されテストされていますが、その ensures 条項は
まだ書かれていません。

### 4.3 I/O：システムコールは列挙された形のみ、WAL の被覆範囲にも境界がある

プロジェクト初期には I/O はすべて `#[unconfined]` でした。
安全ではあるものの、プログラムがファイルに実際に何を
するかについては何も言わない形です。それを
**IO claim** に置き換えました。システムコールのログ全体に
対する ghost 述語で、入口で一度述べ、I/O を行う
呼び出し経路に通して伝播させるものです。証明された主張
（Tier 1）は、ライブラリや CLI が発行するシステムコールは
列挙された形のいずれかである、というものです。
データベース、WAL、作り直し用パスの、指定フラグでの
オープン。列挙される形とは、指定フラグでのデータベース／WAL／作り直し用パスのオープン、作り直しファイルのデータベースファイルへの上書き rename と削除、それらのオープンで得たディスクリプタへのオフセット指定の読み書き、fsync、ftruncate、fstat、close、時計の読み取り、そして CLI の端末まわりの呼び出しです。
それ以外——逐次書き込み、列挙外のオープン、ソケット、
exec——があれば証明は失敗します。

形の上に、**occupancy**（被覆）の ensures（Tier 2）が、
書き込みがどこまでを覆うかを、ファイルセッションの
履歴の言葉で制限します。全体を通して重要な限定が
二つあります。被覆はオープン時点の WAL 末尾である
`base` からの相対であり、再オープン時には既存の
接頭辞は除かれます。また、素のミューテックスが
ディスク層より上でセッションの同一性を隠すため、
そこでの被覆は WAL を開いたセッション全体にわたる
バイト単位の*和集合*です。各バイトはどれかの
セッションによって書き込まれた、ということであって、
特定の一つのセッションである必要はありません。
これは「このセッションがこのバイト列を同期した」という
文字通りの主張より弱いものです。

- ディスク層では、成功した位置指定の WAL 書き込みは
  その範囲と、連続した接頭辞 `[base, covered)` を
  覆います。`covered` は、書き込みが被覆済み接頭辞の
  先から始まった場合を除き、書き込みの末尾まで
  届きます。成功した flush については、WAL を開いたあるセッションが、その接頭辞を覆う書き込みの後に同期して終わったことが保証されます。
- ログマネージャの水位は常に
  `base ≤ flushed ≤ written ≤ next` を満たし、
  `[base, written)` の各バイトは、どれかの
  WAL オープンセッションにおける書き込みで書かれて
  います（セッションはバイトごとに異なって構いません）。
- `flush_exact(target, agree)` の成功は、呼び出し側の agree
  断片が `synced >= target` を満たし、agree 断片の名前が
  ブランド要素の名前に等しいことを含意します。
  目標に届かない同期は、黙って目標を切り下げるのではなくエラーとなり、データベースを使用不能状態（poisoned）にします。ページの書き戻しは、
  ページが履歴的な written-pages 集合に加わり
  `AgreeDbWritten(page)` 断片が発行される前に、呼び出しごとの
  scratch agree 断片を `synced >= page_lsn`（scratch 断片の名前は
  ブランド要素の名前に等しい）の状態にします。written-pages 集合は
  配線（wiring）以降の meeting `write_page` 呼び出しを記録し、
  open 試行をまたいで保持されます。配線前の plain な初期化書き込みは
  含まれません。
- 成功した書き込みコミットでは、トランザクションハンドルの agree
  断片が `synced >= durable_end`（Commit レコードの末尾）を満たし、
  agree 断片の名前がブランド要素の名前に等しいことが、Tier A の
  影／和集合被覆の主張に加えて保証されます。読み取り専用コミットは
  `durable_end` を 0 に戻します。バイト内容と物理的耐久性は
  依然として証明されていません（第7節）。

*証明の筋道:* claim は実行時トークンではなく述語なので、
コードを組み替えずに、ミューテックス、group commit、
並行トランザクションと合成できます。正確な境界
（オフセットと被覆は証明済み、*バイト内容*は比較されず、
上記のコミットと書き戻しの主張は Tier B フェーズ2以降
ブランド要素の名前に結び付いた文字通りの agree 断片の主張であり、
begin／end のスロットの主張はフェーズ3以降文字通りの AuthMaster の
主張であり、ディスク層より上のそれ以外の同一セッション同一性は
主張されない）
を含む設計は
[`design/07-io-claims.md`](design/07-io-claims.md) にあります。

### 4.4 分離性：ダーティリードなし、pin したキーは安定

トランザクション分離の中核です。*pinning access* とは、
キーにロックを取ってその値を観測または設定する操作で、
`get`、`put`／`delete_`（変更前イメージと
read-your-writes を含む）、そして `scan_range` が返す
各キーが該当します。証明されている主張は二つです。

1. **ダーティリードがない。** すべての pinning access は、
   ロックエントリに保持されるキー単位の来歴 ghost により
   「コミット済み」か「そのトランザクション自身の書き込み」
   かに分類される値を観測します。共有ロックしか持たない
   場合は、コミット済みであることが強制されます。
   来歴は正確です。値そのものを保持し、エントリが
   生きている間はセルバイトと実行時に比較され、
   不一致なら答えずに中断します。述べられた範囲内
   ——1プロセス内の1つの `Db`、公開 API 経由、
   トランザクション ID が回り込んでいない——では、
   他者の未コミット変更を観測することは排除されます。
   ハンドルを破棄した書き込みトランザクションや、まだ巻き戻し中のものも
   含みます。巻き戻しが終わるまでロックが保持されるからです。
   範囲外とする唯一の例外は、ロックエントリ削除後や
   再オープン後の再学習です（第7節）。
2. **pin したキーの安定性。** トランザクションがキーに
   共有または排他ロックを持つ間、他のトランザクションが
   そのキーに排他ロックを持つことも、付与されることも
   ありません（排他を持つ場合は共有も同様です）。
   拒否された要求は競合する保持者を特定します。
   他の主体による来歴遷移はそのキーでは起こり得ないため、
   他のトランザクションの更新・削除・上書き挿入が
   来歴の規律を通して効力を持つことはありません。
   保持者エントリとその来歴の分類は、他の
   トランザクションの付与・解放があっても保持されます。
   トランザクションハンドルは pin 済み view の影も
   保持するので（commit、rollback、force-abort で消去）、
   一つのハンドルに対する連続した*成功*操作は時間的に
   合成できます。以前 pin した view は、後の操作が見た
   変更前イメージと等しく、実行時の対応不一致は
   答えずに中断し、`scan_range` は昇順で、範囲内で、
   重複がなく、影と一致するエントリを返します。

合わせて、これらは点キーについての REPEATABLE READ の
要となる部分を、ステップ単位とハンドルの影の形で
押さえたものです。実スレッド実行に対する
interleaving レベルの文字通りの定理にはまだなって
いません（第7節）。**ファントムは明示的に許容**されます。
スキャンは返したキーだけをロックするので、スキャンした
範囲に他のトランザクションが挿入したキーは、再スキャンで
現れることがあります。これは ANSI REPEATABLE READ であって、
直列可能性でもスナップショット分離でもありません。

*証明の筋道:* No-Wait の付与規則と保持者リストの遷移は、
保持者リストの上で正確に証明されています。付与は
要求者を一度だけ、より強いモードで記録し、他の全員を
保存します。解放は要求者だけを取り除きます。
排他保持者は常に単独です。排他補題と来歴不変条件
（「U の未コミットであることは、U が単独の排他保持者で
あることを含意する」）が、残りをステップごとに担います。
ステップ単位不変条件の時間方向への合成も、抽象的な
単一キーのトレースモデルに対する機械検証済み帰納法として
書かれています
（[`crates/jomodb/proofs/Trace.antt`](crates/jomodb/proofs/Trace.antt)
の `pinned_trace_stable`、`other_trace_stable`）。
pin したトランザクションを決して解放しない有限トレースは
どれも、そのトランザクションが pin したままで、
来歴がコミット済みか自身のものである状態で終わり、
トレース中の mark は必然的にそのトランザクション自身の
ものです。抽象トレースと実スレッド interleaving の対応は
非形式です。契約の語彙では他スレッドのステップを
量化できないからで、その旨が明記されています。
正確な主張は
[`design/08-repeatable-read.md`](design/08-repeatable-read.md)、
[`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md)
にあります。

### 4.5 基盤部品：コーデック、CRC、順序、ログ解析

純粋関数の層は、AnTT で書かれた仕様に対して証明されて
います。

- **バイト列とコーデック。** 2/4/8 バイトの
  読み書きの往復。メタページ、ツリーページ、セルの
  符号化／復号の往復と、チェックサム封印と検証の一致。
  ログレコードのコーデックの往復（符号化して復号すると
  元に戻り、復号できるものは符号化である）。
- **CRC-32C。** 実装はすべての入力について仕様と等しく、
  仕様は標準テストベクタ `"123456789" → 0xE3069283` を
  与えます。
- **キー比較**は、返り値の符号が辞書式順序と一致する全順序を定めます。
  「−1、0、1 のいずれかを返す」だけでなく、反射性、
  反対称性、推移性も含みます。
- **ログ解析。** 復旧の解析は WAL の最長の有効な
  接頭辞を返し、述べられた規則でトランザクションを
  コミット済みか敗者かに分類し、真の最大
  トランザクション ID を報告します。次 ID の初期値は
  それを超えます（u64 最大値の場合に限って初期値は存在せず、
  ID を再利用せずにオープンが失敗します）。
- **ページ。** ページ単位の ghost が、イメージの
  バイト列から抽象キー列を復号します。ページ不変条件
  ——4096 バイトのイメージ、互いに重ならない正当なセル、
  キーは狭義昇順で high key 未満——は初期化で確立され、
  構造検証に成功すれば成り立つことが証明されており（検証はバッファプールの
  ロードごとに実行され、失敗したページは信頼されず
  `Corrupt` になります）、各操作の述べられた仮定
  （合法な位置、high key 未満のキー、符号化の上限。
  `split_at` については左側キーが新しい high key 未満）
  のもとで、キー列への正確な効果を伴ってページ操作により
  保存されます。挿入はそのキーだけを加え、
  削除はそのセルだけを取り除き、圧縮とヘッダ書き込みは
  何も変えず、`split_at` は列をちょうど分割します。
  不変条件を満たす葉ページにおける二分探索は、
  抽象キー列の lower bound（挿入位置）を返すことが
  証明されています。

*証明の筋道:* 仕様は
[`crates/jomodb/specs/`](crates/jomodb/specs/)、
不変条件と補題は
[`crates/jomodb/proofs/`](crates/jomodb/proofs/) にあり、
デフォルト戦術と適度な数の手書き補題で全目標が閉じるまで
契約を強化しました。ページ手術の契約はページ不変条件を
条件としています。検証はロード時に実行されますが、
ガード／バッファプールの契約は、ラッチ保持中のページへの操作呼び出し箇所で不変条件が成り立つことまでは保証していません。その保証——実ページに対する木全体の不変条件——は Tier B の作業です（第7節）。

### 4.6 抽象モデルの定理：スキャン、木、復旧、ロールバック

述べたい状態が、契約モデルが自明なロックの向こう側に
あるため、実コード上の契約としてはまだ述べられない主張が
あります（第2節）。それらについては、AnTT の抽象モデル
（[`crates/jomodb/specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt)、
[`design/11-abstract-model.md`](design/11-abstract-model.md)）
の上で主張を証明しています。モデルは意図的に小さくして
あります。ルートのセパレータレベルを持つ葉の連なり
（ルートより下の内部レベル、ページ ID、ラッチ、
バッファプール、容量は抽象化して除去）、単一状態の
スキャン、内容レベルの WAL イベントです。その定理は、
対応するコード側の事実がまだ契約になっていない箇所では、
述べられた仮定を持ちます。

- **スキャンの完全性と順序**：一つの抽象木状態を
  絞り込むと、範囲内のキーがちょうど、昇順で、
  漏れも重複もなく返ります。並行スキャンについての
  定理ではありません。（実コードでは昇順／範囲内／
  重複なしと影との対応が証明済みで、完全性はモデル側でのみ証明されています。）
- **木全体の不変条件**：葉連なり／ルートセパレータの
  モデルで、どこにもキーの重複がなく、葉は昇順であり、
  挿入、削除、分割、ルート分割（高さ1から2への設置）で
  保存されます。
- **クラッシュ復旧**：復旧の目標は、壊れていない
  ログ接頭辞のコミット済み状態であり、キーごとに一致し、
  耐久化された開始内容についての仮定はありません。
  チェックポイント経路と作り直し経路がその目標と
  一致することは、述べられた仮定（チェックポイントを
  またぐ Commit レコードがないこと、最初の変更前イメージが
  正確であること、チェックポイント経路については
  耐久化された内容がチェックポイント前のコミット済み状態と
  等しいこと）のもとで証明されています。
- **やり直しの冪等性**：同じ変更を2回適用しても、
  1回と同じ内容になります（セルの配置は変わって
  構いません。内容は変わりません）。
- **ロールバックの正しさ**：変更前イメージが
  基準内容から正確に連なっていると仮定すれば、
  ロールバックはすべての変更前イメージを復元します。
  挿入したキーは取り除かれ、削除したキーは戻り、
  他のキーは触れられません。接尾辞を巻き戻してから
  保持された書き込み集合の接頭辞で再開することは、
  書き込み集合全体を巻き戻すことと等しくなります。
  モデルが証明するのは、pending undo が再開された
  *場合の*内容の等しさです。shutdown が実コードで
  実際にそれを再開して完了させることは、テスト済みで
  あって証明済みではありません。実コードでは内部の
  中断遷移と来歴遷移が証明済みで、内容レベルの主張はモデル側でのみ証明されています。

これらの定理は機械検証済みですが、抽象モデルと実行コードの対応は非形式な議論であって証明ではありません。「モデル化されたアルゴリズムは正しく、コードがそのモデルを実装していることは議論とテストで裏付けられている」と読むべきもので、上記の契約結果より弱く、テストだけより強いものです。モデルとコードを証明で結び付けることこそが Tier B の目的です。

## 5. 証明と実装の対応表

| 分野 | 証明のある場所 | 平易な意味 |
|---|---|---|
| 安全性、totality | [`crates/jomodb/src/`](crates/jomodb/src/) と [`crates/jomodb-cli/src/`](crates/jomodb-cli/src/) 全体の契約、[`proofs/Invariants.antt`](crates/jomodb/proofs/Invariants.antt) の不変条件 | 証明済み入口から到達できる入力では、溢れも範囲外もゼロ除算もない |
| API 検証、フェーズ | [`tx.rt`](crates/jomodb/src/tx.rt)、[`db.rt`](crates/jomodb/src/db.rt) の ensures | 悪い引数は決して成功しない。内部の中断は本当に中断する |
| IO claim、occupancy | [`design/07-io-claims.md`](design/07-io-claims.md)、[`proofs/Tier2.antt`](crates/jomodb/proofs/Tier2.antt) | 列挙されたシステムコールのみ。WAL 被覆（base 相対、セッションの和集合）と `flush_exact` の下限保証が証明済み |
| ロック付与規則、排他 | [`proofs/RepeatableRead.antt`](crates/jomodb/proofs/RepeatableRead.antt)、[`proofs/Pinned.antt`](crates/jomodb/proofs/Pinned.antt) | 競合するロックは決して共存しない。No-Wait の拒否は保持者を特定する |
| ダーティリードなし | [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md)、[`proofs/Prov.antt`](crates/jomodb/proofs/Prov.antt) | 観測値はコミット済みか自身のものに分類され、エントリが生きている間は来歴とバイト単位で一致する（再学習は範囲外） |
| pin の安定性、トレース | [`design/08-repeatable-read.md`](design/08-repeatable-read.md)、[`proofs/Trace.antt`](crates/jomodb/proofs/Trace.antt) | pin したキーに対する他者の遷移のステップ単位の排除。抽象トレースに対する帰納法 |
| コーデック、CRC、順序 | [`specs/Bytes.antt`](crates/jomodb/specs/Bytes.antt)、[`specs/Codec.antt`](crates/jomodb/specs/Codec.antt)、[`proofs/ErrCrc.antt`](crates/jomodb/proofs/ErrCrc.antt) | 往復が成り立つ。CRC は仕様とテストベクタに一致する。比較は辞書順である |
| ページ、分割、探索 | [`specs/Page.antt`](crates/jomodb/specs/Page.antt)、[`proofs/Page.antt`](crates/jomodb/proofs/Page.antt) | ページ不変条件、正確な手術効果、分割はキー列をちょうど二つに分ける、探索は lower bound |
| ログ解析 | [`specs/Recovery.antt`](crates/jomodb/specs/Recovery.antt)、[`proofs/Recovery.antt`](crates/jomodb/proofs/Recovery.antt) | 最長の有効な接頭辞、コミット済み／敗者の分類、実際の最大トランザクション ID |
| スキャン／木／復旧／ロールバックのモデル | [`specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt)、[`proofs/Abstract.antt`](crates/jomodb/proofs/Abstract.antt)、[`design/11-abstract-model.md`](design/11-abstract-model.md) | モデルレベルの正しさ。コードへの橋渡しは非形式 |
| Tier B 代数 | [`specs/Algebra.antt`](crates/jomodb/specs/Algebra.antt)、[`proofs/Algebra.antt`](crates/jomodb/proofs/Algebra.antt)、[`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md) | フェーズ0 specs 変更を含む数え上げ付き表明代数は単体で証明済み。組み込みはフェーズ3（ブランド配管、セッション断片、AuthMaster begin／end + TxView バンドル）まで実装済み、フェーズ4–7は未実装 |

## 6. 形式化の過程で見つかったこと

主張を形式化することは、それが間違っていたと発見する
良い方法です。注目すべき発見は、拒否された証明目標、
設計レビュー、監査、反例テストから得られ、
いずれもコードか主張のどちらかを修正し、設計文書に
記録されています。

- **分割直後のクラッシュでデータベースが使えなくなり得た**：
  新しいルートを指すメタデータが、ルートページ自体より
  先にディスクへ届くことがあり、再オープンが恒久的に
  失敗しました。短い読み取りは今では WAL からの
  作り直しを引き起こす破損として分類され、新しいルートは
  メタデータが永続化される前に書き戻されて同期されます。
- **失敗した巻き戻しの後にチェックポイントが書かれ得た**：
  敗者の書き込みを確定させてしまう問題です。
  チェックポイントは今では force-abort の完全な成功で
  ゲートされ、pending-undo 状態は再試行のために保持されます。
- **1978 バイト値の保証は偽である**：混合ワークロードでは、
  大きな値の後に最大長のキーが来ると、1978 バイトの値が
  配置不能になることがあります。保証は、述べられた形で
  証明するのではなく、反例テストとともに文書で弱められました。
- **偽だった契約条項**：コミット済みトランザクションに
  成功を主張する中断、借用の間違った側について述べられた
  ページガード条項、ロックを取る関数への `#[total]` の主張。
  いずれの場合も証明が拒否し、コードか条項が修正されました。
- **ファントムは実際に起こる**：Lean 版と同様、スキャンは
  返したキーだけをロックします。分離性の主張は、後から
  偽だと分かるのではなく、最初から ANSI の形で述べられました。

## 7. 証明されていないこと（正直な線引き）

- **Tier B フェーズ4–7は未実装です。**
  この master では、Tier B は単体のカウント付き表明代数（counted assertion algebra）
  にフェーズ0の specs 変更を証明したものに加え、実行系への
  組み込みフェーズ1–3からなります。すなわち公開ブランド API
  （`Db<B>`／`Tx<B>`）、base／reservoir、sealing、parked 断片
  （暫定 `known_pages` は空）、セッション断片、AuthMaster の
  begin／end と `TxView` バンドルの骨格（pinned リストは空。
  書き込み履歴は各 write push で正確に追加され、不変条件としては
  Tier A の write-set 写像を undo pop を跨いで保持される接尾辞で
  拡張します）です。実行系について
  証明されている文字通りの同一性の主張は、第4.3節のコミットと
  書き戻しの agree 断片の主張と、フェーズ3の begin／end スロットの
  主張だけです。残りの組み込み——pin 断片と `TxView` の pinned
  ミラー、交換（exchange）形式のロック表遷移、実コードに
  未実装であり、実行系に対するそれ以上の Tier B の主張は
  なされていません。フェーズ4はこの作業ツリーに実装済みです。
  stripe 断片と AuthKey ミラーを各 stripe mutex 内で所有し、entry の
  half を除去し、学習済み provenance を entry 削除後も runtime deposit
  に保持して学習済みキーに対する削除後再学習を廃止し、grant／denial／
  re-lock／upgrade／release-one／2つの shared holder／validate
  learn・compare／全 mark（初回・重複 write、commit、重複・poisoned
  commit、undo と重複チェーン undo）に対する bundle+stripe および
  bundle+stripe+master の operated exchange を実行経路で実際に交換し、
  `TxView` pinned ミラーを埋め、mark-before-put を交換へ移しています。
  正確な条件付きフォールバックは次のとおりです。bundle の一致が
  失敗した場合（bundle が無い、またはその断片が stripe の AuthKey
  ミラー、pin ミラー、holder、deposit、write set のいずれかと一致
  しない場合）、その操作は bundle 断片を破棄し、該当する場合は
  bundle state を `AbsentFinishing` へ移し、正確な runtime 経路を
  続行します。その操作については交換の主張はせず、runtime 結果は
  契約に stated された正確な条件付き結果です（例えば denial や
  validate-None では pin ミラーは不変で、bundle state は不変または
  `AbsentFinishing` です）。フェーズ5はこの作業ツリーに部分的に実装済みです。
  registry 断片は buffer pool、tree、lock manager で共有される
  registry mutex に置かれ、page ミラー、known-pages／bound、
  tied／range／position の逆引き index ミラーが、registry の
  完全性、leaf の tied 非交性、range の非交性、index 不変条件を
  満たします。reservoir はこれらのミラーと AuthKey deposit を
  open 試行を跨いで保持し、prepare 調整では tied 状態と
  deposit／auth_keys をリセットして（最終試行では auth_keys は空）
  shape epoch を増やします（epoch 上限 u64::MAX - 1 では交換前に
  wiring が失敗します）。learn と全 mark は
  bundle+stripe+registry+master の順で join し、
  master／registry の known-pages／bound の一致と、そのキーを
  tied している全 leaf が期待される lookup 値（learn では学習値、
  mark ではその mark に stated された before／prev／new 値）を
  持つことを確認します。registry が無い、一致が失敗する、または
  tied lookup が食い違う場合は、同じ正確な条件付きフォールバック
  （bundle を破棄し、その操作については交換を主張しない）になります。
  フェーズ5の chunk 2 もこの作業ツリーに実装済みです。
allocation 成功後の orphan 作成、未知ページの routed fetch
load における lazy な page 表明作成、既知ページ（旧 variant
を問わない）の loaded leaf／internal variant への load 遷移、
pool state を解放した victim reservation 時点（victim
write-back の前。claim が巻き戻っても reset は残ります）の
claim-time tied reset、write latch 下で internal ページへ
posting する際の separator tie は、いずれもその順序で
registry+master を join し、candidate ミラーは affected-pair
条件（変更ミラーの canonical 性と self-ok、全 candidate 表明
に対する pair 条件。変更されていない pair は旧来の pairwise
事実を保持）で検査され、tied／range／position index は
増分的に維持されます（変更ミラーの旧エントリを除去し新
エントリを挿入。作成時は position エントリも挿入）。loaded
表明と claim-reset 表明は tied-empty の `Keys(empty)` で、
header_tied と range_known は false、deposit は何も主張
しません。separator tie は separator-only です（deposit
エントリが posting された child になり、`Keys(S)` は
`Keys(S + {key})` になり、`FullRange` は不変で、header
フィールド、header_tied、range_known は不変）。作成時は
bound を `max(bound, pg + 1)` へ引き上げます。
`pg == u64::MAX` では表現可能な bound が存在しないため
交換は拒否されます。create／rebuild root 表明（fresh root
leaf page 1、tied `FullRange`、空 cells）は create／rebuild
の `build_inner` 後に配線され、fresh wiring の空 registry
（ミラー、known_pages、master auth_keys が空）の場合にのみ
成立し、引き継がれた known pages がある場合は正確な
フォールバックになります。guard snapshot は latch 取得後
（latch -> registry）に取られ、read guard では履歴的で、
write guard は自身の registry 交換後に refresh します。
上記の各交換には同じ正確な条件付きフォールバックがあります。
registry／master が無い、master／registry の
known-pages／bound が一致しない、作成 id が既知である
（rebuild 後に再利用された allocated id を含み、その場合は
reset 表明が保持されます）、該当する場合に load／claim／
separator の対象が未知である、bound overflow、range_known
時に separator key が表明範囲外または image high key の
外にある、loaded ミラー構築が失敗する、または candidate
検査が失敗する場合は、ミラー、index、断片は不変で、
runtime 操作は正確に続行し、その操作には交換の主張は
付きません。フェーズ5の chunk 3 もこの作業ツリーに
実装済みです。leaf write latch 下の writer tie は
bundle+stripe+registry を join し（master は join しません）、
recovery redo／undo tie は master の auth_keys が空である
ことを条件に registry+master を join して AuthKey deposit を
作らず、通常の abort undo は mark 交換の前に before image を
bundle+stripe+registry で tie し、同一キーの重複 undo は
bundle+stripe+registry+master を join する単一の
tie + re-mark 交換を使います（registry が before image を
tie するのと同時に provenance が Committed(prev) から
Committed(before) へ、pin observation が Known(prev) から
Known(before) へ移り、TxView write-set エントリが ghost
状態で原子的に pop されます。tie が re-mark した不在キー
erase は NotFound ではなく Ok を返します）。各 tie は対象
leaf の deposit エントリを適用後の存在／値に設定し（erase
ではセルを除去して不在を tie します）、Keys tied 集合へ
キーを加え、既知範囲が保持される場合（range_known が
設定済みで、キーが [low, high) に入り、コピーした header の
high／right が一致する場合）にのみ FullRange を維持し、
そうでなければ FullRange を
Keys((deposit ∩ old_range) ∪ {key}) へ降格させ、latched
page から header high／right／lsn／dirty をコピーして
header_tied を true とし low は変えず、そのキーを tie して
いる他の全 leaf を正規化します（Keys(S) は S からキーを
除いた集合へ、キーを含む FullRange は range_known を
保持したまま Keys((deposit ∩ old_range) からキーを除いた
集合) へ降格し、不在 tie を落として範囲外 deposit セルは
tie しません）。ページ全体の再 tie は主張しません。
成功した writer／undo tie は pin mirrors を
set-pin 形へ並べ替える場合があり、mirrors リスト不変は
主張しません。フェーズ5の chunk 4 もこの作業ツリーに
実装済みです（未コミット）。対象は、transactional／
recovery／internal split の二分形式と chain 形式に対する
split activation、および root publication です。
activation は親ページ書き換えと同じ latch 保持の中で
行われ、親表明は縮小後のグループへ移り、各 sibling は
OrphanPage から leaf／internal content へ、単一の join
交換で遷移します（transactional leaf は
bundle+stripe+registry+master、同一キー重複 undo では
activation と re-mark を結合、recovery leaf は auth_keys が
空であることを条件に registry+master、internal は
registry+master で呼び出し側 bundle は join しません）。
tied 状態はコピーした image から構築するのではなく親から
分割されます。以前に tie されていたキー／separator は
その範囲を含むグループへ移り、新たに tie されるのは
引き金となったキーだけです（leaf では適用後の存在／値を
伴う put キー、internal では posting が split を引き起こした
separator で、それがグループ内に入る場合のみ。cut
separator は上方へ posting される時点、または root
publication で tie されます）。FullRange グループは
FullRange の親からのみ生じ、sibling の範囲は正確であり、
親グループの下限は以前から既知だった場合にのみ保持され
ます（未知の親下限を負の無限大として主張することは
ありません）。同じ交換でグループ外の表明も正規化されます。
グループの tied キーは他の leaf から除去され、グループ
範囲と重なる、グループ tied キーを deposit に持つ、または
範囲内にグループ tied キーを含む FullRange leaf は
Keys((deposit ∩ old_range) からグループ tied キーを除いた
集合) へ降格し、既知範囲が重なる同種の表明（internal は
同レベルのみ）は range_known／header_tied を消去し、
internal FullRange は Keys(deposit separator ∩ old_range) へ
降格します。activation 後の separator posting は separator
だけを tie します（deposit エントリは posting された子に
なり、Keys(S) は S にキーを加えた集合へ移り、FullRange は
そのままです。header はコピーせず、header_tied／
range_known は不変です）。これは posting 自体が internal
node を split させる場合も含みます。root publication では、
用意した root フレームの write latch を、構築から正確な
image 構築、flush-under-guard（保持中の guard から image を
コピーし、再 latch はしません。dirty_requested は flush
成功時にのみ消去されます）、sync、root latch 下での
期待 root の swap、そして registry+shape+master を join する
publication 交換まで連続して保持します（orphan は
level+1 の全範囲 FullRange internal content として
header_tied と range_known を伴って activation され、
既知範囲を持つ root 以外の同レベル internal 表明はすべて
範囲正規化され、TreeShape(new_root, level+1, epoch+1) が
前任 shape に対して発行されます）。latch は publication の
後、または flush／sync／swap の失敗によりそのページが
永遠に orphan のままであると決まった後にのみ解放され、
swap に負けた競合する用意済み root は何も発行しません。
raw test-helper 適用（kind 0）は activation を行わず、
主張も持ちません。candidate 構築は依然として mirror
リストを走査／clone するため、それより強い正規化コスト
上限は主張しません。正確な条件付きフォールバックは
全体に適用されます（registry／master／shape が無い、
known-pages／bound または shape の不一致、対象が未知、
leaf／internal でない、または orphan でない、
template／親／candidate／分割／グループが引き金キーを
tie すること／引き金 lookup の検査失敗、bundle／stripe
一致失敗、level または epoch のオーバーフロー、runtime
swap 成功後の publication 不一致）。runtime は正確に続行し、
writer／undo bundle フォールバックは bundle を破棄し
（該当する場合は AbsentFinishing）、失敗した交換では
mirrors、index、断片は不変で、その操作には交換の主張は
付きません。同一キー重複 undo の remark activation 後に
separator posting が失敗した場合は、呼び出し側の
mirrors／write-set ビューを復元して bundle を破棄し、
undo ステップが正確に再試行できるようにします。
tied residency の主張は、第6.2節の tied-residency 形式で
述べられるようになりました（chunk 5、作業ツリー、
未コミット）。抽象写像は、合成されたアサーション上の
`map_lookup`／`own_lookup` であり、コミット済みの値、
未コミットの before-image（コミット済み写像）と
new image（書き手自身のビュー。put では `Some v`、
erase では `None`）、未知キーに対する tied セルまたは
tied な不在、tied セルと既知の pin 観測が provenance と
一致すること、対象ページが registry にある場合に
tie 対象と tie 済み registry が適用イメージを正確に
保持すること、registry のみの遷移に対する他キーの
provenance レベルでのフレーム、load／reservoir リセットが
何も tie しないこと、root publication／separator tie／
internal 遷移が tied leaf lookup を保存すること、
範囲内の FullRange leaf を locate が tie し、untied な
Keys deposit セルには何も主張しないこと、エントリごとの
`ScanMapOk` についての定理が証明されています。
この形式を名指しするコードの ensures は、Tx の
observed／temporal および scan の順序／正確さの ensures、
tree の writer-tie ctx／bundle／mirror ensures、そして
今回追加された fetch／locate を通じた guard snapshot の
同一性、tree get／lookup の値の上限、tree scan の境界
ensures です。reservoir の tied／deposit リセットは
rebuild 試行をまたいで再テストされ（最終試行では
`auth_keys` が空。4フレームのプールで上書き／削除／
scan／再オープン）、stress phase E は4フレームのプールで
split／evict／load／未投稿 sibling への下降と再オープンを
カバーします。scratch mutation は拒否されました。
コミット済み写像が未コミットの new image を読むこと、
tied lookup が tied 状態を無視すること、tie 正規化の省略、
リセットが tied 状態を保持することです。正確な条件付き
フォールバックは全体を通じて適用されます。失敗した交換は
その操作に主張を付けず、runtime の結果は正確です。
フェーズ6（実コード上の recovery fold）も着地しました。
fold は、コードが実際に適用する列の上で述べられます。
すなわち、コミット済み after-image をログ順に redo し、
続いてキーごとに最初の before-image を undo する列です
（`specs/Abstract.antt` の `fold_images`／`redo_apps`／
`undo_apps`／`recovery_apps`／`rebuild_apps`）。
通常の復旧はベース相対です。
`recovered = fold_images base_map (recovery_apps
segment)` であり、したがって `recover_abs base_map
segment` と等しく、すべてのキーで `target_image` と
一致します（`proofs/Abstract.antt` の `recovery_fold`）。
ここで `base_map` は復旧中に読み込まれた DB ファイルの
ページから組み立てられる写像で、列挙はされません。
セグメントが触れなかったキーは fold の中でベース値を
保ちます（`fold_images_frame`）。torn-page rebuild は
完全です。`rebuilt = fold_images empty_map
(rebuild_apps whole_prefix)` であり、したがって
`committed_content` そのものと一致します
（`rebuild_fold`）。checkpoint をまたがないことと
最初の before-image が正確であることの仮定の下では、
両経路は一致します（`fold_both_paths`）。
redo／undo の tied application は registry+master に
join し、tie 正規化と対象自身の範囲正規化を伴います
（downgrade は `old_range` と交わり、対象は
`Keys(S)` から `Keys(S ∪ {k})` へ、separator posting は
separator のみを tie して header のコピー／更新も
`header_tied` の設定も行いません）。復旧時の split
activation は、`auth_keys` が空の下で registry+master に
join します（leaf。internal も registry+master）。
いずれもフェーズ5で着地した形です。コード側の undo の
半分は `run_recovery` の ensures です。コミット済みで
ない loser エントリの before-image はすべて、outcome が
返す applied undo list に含まれます（publication で
破棄される、相異なる loser キー数に比例する一時状態）。
`apply_image` は適用キー／イメージの上限を ensures
します。`Db::open` の publication ensures は
（`open_existing_once`／`open_existing` を通して）
master seed の active 集合と `auth_keys` が空で、
`master_next >= 1` であることです。所有者の決定は
最終です。open scan は行わず（lazy learn 境界が主張の
文言そのものです）、segment-key deposit も作りません
（`design/10` 第5.7節の costing note。`Db` の存続期間
全体にわたり相異なるセグメントキー数に比例するメモリを
要し、買えるのは初回 lock 前に evict／load された
セグメント接触キーだけです）。したがって `auth_keys` は
空で公開され、触れられていない untied キーに対する
ベース写像との初回 learn の等式は主張しません。
orphan と internal のアサーションは抽象写像に tied cell を
寄与しません（`proofs/Algebra.antt` の
`tied_lookup_orphan`／`tied_lookup_internal`／
`map_lookup_orphan_internal`）。到達不能なコピー／ゼロ
ページを DB ファイルへ追加した runtime テスト（正確な
scan、ghost の不在、再オープン）でも確認され、fold は
通常経路と rebuild 経路の双方で正確な scan により
テストされます。scratch mutation は拒否されました。
undo の before-image 復元を省略すること（代わりに
`None` を適用すること）は `run_recovery` の undo
ensures を破ります。抽象側の witness は
`undo_omitted_not_fold`／`undo_after_not_before` です。
正確な条件付きフォールバックは上記のとおり全体に
適用されます。主張しないものは、guard ensures としての locate の
イメージ範囲／level（guard モデルはラッチされたイメージの
同一性を公開しません）、tree 層だけの抽象写像（写像の
主張は Tx の pinning validation で観測される合成
アサーション上のものです）、未知で untied なキーに対する
復旧ベース写像との初回 learn の等式（上記の `None`
ベースケース。lazy learn 境界は最終で、open scan も
segment-key deposit もありません）、通常復旧のベース
写像の列挙やセグメントレコードに対する WAL バイトの
同一性、実行系に対する完全な Tier B の主張です。
load／learn の境界として、learn は上記の tied-lookup 検査の
下でのみ主張され、load 遷移は tied 状態を空へリセットする
ため、claim／load サイクル前に学習された tied 主張は
それを越えて存続しません。設計は
  [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md)。
  なお、[`design/08-repeatable-read.md`](design/08-repeatable-read.md)
  と [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md)
  の現状に関する記述は、一部の Tier A 作業より前のものであり、
  この文書と食い違うように見える場合は、
  [`docs/VERIFICATION.md`](docs/VERIFICATION.md) と
  `design/10` 第6.1節が優先します。
- **抽象モデルの橋渡しは非形式です。** スキャンの完全性、
  木全体の不変条件、定理Bの復旧、やり直しの冪等性、
  内容レベルのロールバックは、モデル（第4.6節）の上で
  証明されており、コードの上ではありません。
  抽象トレース帰納法も、実スレッド interleaving との
  対応を機械検証していません。
- **I/O のバイト内容と物理的耐久性。** 呼び出しの形、
  被覆と水位に関する境界は証明済みですが、どのバイトが
  ファイルに届くか、クラッシュで何が残るかは証明されて
  いません。「コミットが成功した、ゆえにデータは
  クラッシュを生き残る」は、クラッシュテスト
  （kill -9、壊れたページの作り直し、C++ 実装との
  相互クラッシュ復旧）で担保されており、証明では
  ありません。
- **古いイメージの再学習。** ロックエントリが削除された後や
  データベースが再オープンされた後、キーの最初の観測は
  コミット済み来歴として学習されます。ちょうどその時点で
  古いがチェックサムは正常なイメージは、現在の内容として
  定義され、正確な来歴の主張の範囲外とされています。
- **デッドロックが起こらないことと公平性**は、述べられてもおらず、
  まして証明されていません。No-Wait は競合する
  トランザクションが中断し、競合下で飢餓し得ることを
  意味します。ラッチ順序は設計上の性質であり、
  ストレス下でテストされています。
- **終了性と panic が起こらないこと**は、`#[total]` が主張される
  箇所でのみ成り立ちます。
- **テストヘルパー**（`jomodb-test-helper`）は
  `proved = False` で、検証の範囲外です。`tests/` の
  すべても同様です。C++ 実装とのバイト互換性は
  双方向にテストされており、証明されていません。
- **信頼の前提。** 結果は、第8節に示すコミットの
  Rattle コンパイラ、その標準ライブラリ契約、AnTT を
  信頼しています。公理は使われておらず、ユーザー定義の
  `Owns` インスタンスも追加されていません。
  これが変われば、ビルドが公理を表示し、この文書の
  更新が必要になります。

## 8. 自分で検証する方法

```sh
bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli
```

Bazel 9.3.1 が `.bazelversion` に固定されています
（bazelisk が取得します）。Rattle ツリーが必要です。
`MODULE.bazel` は絶対パスの `local_path_override` で
それを指しているので、ツリーが別の場所にある場合は
そのパスを編集してください。ビルドは、すべての証明目標が
証明された場合にのみ成功し、依拠した公理を表示します
（現在はなし）。開発と検証では、コミット
`3237c1496bb7566637d2bacf51c67d8c984d4e56`
（"Initial release"。コンパイラにはバージョン番号が
ないため、コミットハッシュがバージョン識別子です）の
Rattle ソースツリーを使いました。クリーンビルドの
記録は
[`docs/verification-build-output.txt`](docs/verification-build-output.txt)
にあります。これはコミット `7f5b07b`、Tier B 代数ゲートより
前に記録されたもので、現在の master のビルド記録というより、
Tier A 検証ビルドの証拠です。`flush_exact` の短い同期の
検査を取り除くと拒否される、という負の対照（negative control）も含まれています。

クラッシュスイートや（スキップされるか C++ ツリーが
利用できない場合を除き）C++ 相互互換スイートを含む
振る舞いテストは次のとおりです。

```sh
./tests/run-all.sh
```

通常の `./build.sh` ビルドは、同じソースを
`rattle build --unproved` でコンパイルします。
同じプログラムですが、証明検査はなく、保証もありません。

保持されているブランチが証明の節目を示しています。
`no-verification`（検証前）、`pre-section5-proof`
（セクション5範囲の証明の取り組みの前）、`pre-tier-b`
（ブランド再設計前）です。

## 9. 用語ミニ辞典

| 用語 | 意味 |
|---|---|
| 契約 | `requires`／`ensures` の組。呼び出し側が満たすべきことと、関数が保証すること |
| 証明義務／目標 | ビルドが証明を要求する事実。例えば「この添字は範囲内である」 |
| ghost | 証明にだけ存在する状態やフィールド。実行時には存在せず、コストもかからない |
| 不変条件 | 各ステップで保たれる事実。型に対するものやループをまたぐものなど |
| 公理 | 証明せずに仮定する事実。このプロジェクトでは使っていない |
| IO claim | システムコールのログに対する ghost 述語。列挙された形の呼び出しだけが起こり得る |
| occupancy（被覆） | 証明済みの書き込み／同期がどのバイト範囲を覆うか。セッション履歴の言葉で表す |
| provenance（来歴） | 現在の値がコミット済みか、あるトランザクションの未コミット書き込みかという、キー単位の記録 |
| pinning access | キーにロックを取ってその値を観測または設定する操作 |
| ファントム | 繰り返した範囲スキャンに新しいキーが現れること。ANSI REPEATABLE READ が許す |
| WAL ルール | ダーティページを書き戻す前に、そのページの LSN まで WAL を同期する規則（ここでは Tier A の水位に関する形で証明済み、第4.3節） |
| セッション／base／影 | ファイルセッションは開いたファイル一つの履歴。`base` はオープン時点の WAL 末尾。影はハンドルに保持される、水位の契約から見えるコピー |
| ブランド（Tier B） | ghost 状態を一つのデータベースインスタンスに結び付ける型レベルの同一性。契約が共有状態を特定できるようにする |
| 抽象モデル | アルゴリズムの数学的モデル。AnTT で証明され、コードへの橋渡しは非形式 |
