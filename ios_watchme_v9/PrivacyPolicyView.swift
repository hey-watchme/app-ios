//
//  PrivacyPolicyView.swift
//  ios_watchme_v9
//
//  Generated from the website's page (web_marketing/app), which is the source of the text.
//  Do not edit the wording here: change the site's page and generate again
//  (platform/scripts/policy_to_swift.py).
//

import SwiftUI

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("最終更新日: 2026年12月25日")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text("WatchMe Team（以下「当社」といいます）は、本アプリケーション（分析結果のレポートを表示するサイト https://app.hey-watch.me を含みます。以下「本アプリ」といいます）および本ウェブサイト（https://hey-watch.me）におけるユーザーの個人情報の取扱いについて、以下のとおりプライバシーポリシー（以下「本ポリシー」といいます）を定めます。")
                            .font(.body)
                            .foregroundColor(.primary)
                            .padding(.bottom, 10)

                        Group {
                            PolicySection(
                                title: "1. 収集する個人情報",
                                content: """
                                当社は、本アプリおよび本ウェブサイトの提供にあたり、以下の個人情報を収集します。

                                【アカウント情報】

                                • メールアドレス（Apple または Google のアカウントでログインした場合は、各社から受け取るもの。Apple の「メールを非公開」を選んだ場合は、Apple が発行する転送用のアドレス）
                                • パスワード（メールアドレスで登録した場合。暗号化して保存）
                                • ユーザー名・プロフィール画像（任意）

                                【分析対象（お子さまなど）の情報】

                                • 名前、生年月日・年齢、性別、気になること、ご家族などまわりの人の呼び名と関係、よく過ごす場所など、利用者が登録した情報（任意）

                                【録音と分析のデータ】

                                • iPhone で録音した音声、および利用者が取り込んだ動画・音声ファイルの音声
                                • 録音日時とタイムゾーン
                                • 音声から作る文字起こし、会話の指標（話した量・速さ・間など）、声の特徴、周囲の音、場面ごとの記録（誰が誰に、どんな調子で話したか）、出来事（叱る・褒める・笑う などの回数）、分析の文章
                                • アプリが出す確認の質問への回答、利用者が書いたコメント
                                • 録音した時間（利用できる量の管理のため）
                                • デバイスの識別情報、プッシュ通知のための識別子、録音の保存や通知の既読状況、お問い合わせ・不具合報告の内容とアプリや端末のバージョン情報

                                録音には、利用者本人のほか、ご家族やお子さまなど、その場にいる方の声が含まれます。

                                【本ウェブサイトでのアーリーアクセスのお申し込み】

                                • お名前、メールアドレス
                                • 性別、年齢、コメント（任意）
                                """
                            )

                            PolicySection(
                                title: "2. 個人情報の利用目的",
                                content: """
                                収集した個人情報は、以下の目的で利用します。

                                • 録音の分析と、その結果の表示（日ごとの変化、出来事の回数など）
                                • 数えた出来事の場面の再生（「録音の音声を残す」の項目のとおり）
                                • 分析が終わったことなどのお知らせ（プッシュ通知、アプリ内のお知らせ）
                                • 登録やアカウントの削除など、サービスに関する大切なお知らせのメール
                                • 利用できる録音時間の管理
                                • ユーザーサポートの提供
                                • 録音回数や利用日数、通知の既読状況などの集計と本アプリの改善
                                • 利用規約違反への対応
                                • アーリーアクセスのお申し込みへのご連絡とご案内

                                本アプリの分析は、医療的な診断を行うものではありません。
                                """
                            )

                            PolicySection(
                                title: "3. 個人情報の管理",
                                content: """
                                当社は、個人情報を以下の方法で適切に管理します。

                                【セキュリティ対策】

                                • 通信の暗号化（TLS）と、保存するデータの暗号化
                                • 利用者は、自分が登録した分析対象と、共有を受けた分析対象のデータだけを閲覧できます

                                【保存場所】

                                • データは日本国内（東京）のサーバーに保存します。分析の一部は、下記の外部サービスで処理します（文字起こしに使う ElevenLabs では、音声と文字起こしが米国のサーバーに保存されます）

                                【保存期間】

                                • 音声: 当社サーバーの一時保存用の音声は、保存から通常3日で削除します。「録音の音声を残す」の設定に応じて保存する再生用のコピーは、これとは別に保存します（9. のとおり）
                                • 文字起こし・分析結果・分析対象の情報: アカウントがある間保存し、アカウントの削除とともに削除します
                                • アカウントを削除すると、そのアカウントだけで見ている分析対象の録音と分析結果、分析対象の情報、プロフィール画像も削除します。ほかのアカウントとも共有している分析対象のデータは、共有だけを解除して残します
                                • アーリーアクセスのお申し込みの情報: ご案内が終わるまで保存します。削除をご希望の場合は、下記の窓口までご連絡ください
                                """
                            )

                            PolicySection(
                                title: "4. 個人情報の第三者提供",
                                content: """
                                当社は、以下の場合を除き、個人情報を第三者に提供しません。

                                • ユーザーの同意がある場合
                                • 法令に基づく場合
                                • 人の生命、身体または財産の保護のために必要な場合
                                • 公衆衛生の向上または児童の健全な育成の推進のために必要な場合
                                • 国の機関等の法令の定める事務の遂行に協力する必要がある場合
                                """
                            )

                            PolicySection(
                                title: "5. 外部サービスの利用",
                                content: """
                                本アプリは、録音の分析と保存のために、以下の外部サービスを利用しています。各サービスに送ったデータは、本アプリの処理のためだけに使われ、各社の AI モデルの学習には使われない契約・設定で利用しています。

                                【ElevenLabs（Speech to Text API）】

                                • 文字起こし（音声を送ります。音声と文字起こしは、同社の米国のサーバーで処理・保存されます）
                                • プライバシーポリシー: https://elevenlabs.io/privacy-policy

                                【Google（Gemini API）】

                                • 文字起こしの予備（ElevenLabs で文字起こしができないときに、音声を送ります）
                                • プライバシーポリシー: https://policies.google.com/privacy

                                【OpenAI（API）】

                                • 録音を聞いての、場面・話している人・やりとり・声や音の記録と、分析の文章、確認の質問の作成（音声、文字起こし、声の測定値、登録された分析対象の情報を送ります）
                                • プライバシーポリシー: https://openai.com/policies/privacy-policy

                                【Amazon Web Services（東京リージョン）】

                                • 音声の保存と分析の処理
                                • プライバシーポリシー: https://aws.amazon.com/privacy

                                【Supabase（東京リージョン）】

                                • ログインとデータベース、アーリーアクセスのお申し込みの保存
                                • プライバシーポリシー: https://supabase.com/privacy

                                【Resend】

                                • 登録やアカウントの削除などをお知らせするメールの送信（メールアドレスを送ります）
                                • プライバシーポリシー: https://resend.com/legal/privacy-policy

                                【Apple・Google】

                                • ログイン（Apple でサインイン、Google でログイン）と、プッシュ通知の配信（Apple）
                                • プライバシーポリシー: https://www.apple.com/legal/privacy/

                                本ウェブサイトは、以下の外部サービスを利用しています。

                                【Vercel】

                                • 本ウェブサイトの配信
                                • プライバシーポリシー: https://vercel.com/legal/privacy-policy

                                【Resend】

                                • アーリーアクセスのお申し込みを当社の窓口へ知らせるメールの送信
                                • プライバシーポリシー: https://resend.com/legal/privacy-policy
                                """
                            )

                            PolicySection(
                                title: "6. Cookie などの使用",
                                content: """
                                iPhone のアプリは Cookie を使いません。レポートを表示するサイト（https://app.hey-watch.me）は、ログインの状態を保つために、ブラウザの保存領域（Cookie に類する技術）を使います。

                                本アプリと本ウェブサイトは、広告のため、または利用状況を分析するための Cookie を使っていません。
                                """
                            )

                            PolicySection(
                                title: "7. 子どものプライバシー",
                                content: """
                                本アプリは、保護者が利用者となり、お子さまを分析対象として登録して使うことを想定しています。13歳未満の方が自分でアカウントを作ることは想定していません。

                                お子さまの声や情報は、保護者である利用者の判断と同意のもとで録音・登録してください。お子さまの情報の削除は、分析対象の削除、またはアカウントの削除で行えます。
                                """
                            )
                        }

                        Group {
                            PolicySection(
                                title: "8. 以前の研究協力について",
                                content: """
                                現在、研究協力の新規受付と、研究用の音声の追加保存を停止しています。以前に協力された方は、マイページから協力を取りやめられます。

                                • 以前に同意を得て研究用に保存した音声は、本アプリの分析の改善（精度の確認や、分析に使うモデルの評価・学習）のためだけに使います。外部に提供したり、公開したりしません
                                • 取りやめた場合: 研究用に保管した音声を削除します（同じ分析対象を共有している別のアカウントが協力している場合、その分析対象の音声は残ります）
                                • アカウントや分析対象を削除したときも、保管した音声を削除します
                                • いつ、どの内容に同意したかを記録します
                                """
                            )

                            PolicySection(
                                title: "9. 録音の音声を残す（任意）",
                                content: """
                                初めてログインしたときに、録音の音声を残すかどうかを選べます。残すかどうかは任意で、マイページでいつでも変更できます。再生用のコピーを保存するかどうかは、分析対象のオーナー（録音・編集できる人）の設定だけで決まり、オーナーのうち誰かが残す設定にしている場合に保存します。閲覧のみの利用者の設定は影響しません。

                                • 残す場合: 録音の音声（圧縮したもの）を保存し、数えた出来事（叱責や褒め言葉など）のその場面を、利用者があとから再生できるようにします。再生できるのは、その分析対象を見られる利用者だけです。研究や分析の改善には使いません
                                • 残さない場合: ほかのオーナーが残す設定にしている場合を除き、再生用のコピーは保存しません。当社サーバーの一時保存用の音声は、保存から通常3日で削除し、それまでは再生できます
                                • やめた場合: それまでに残した再生用のコピーを削除します（ほかのオーナーが残す設定にしている分析対象のコピーは残ります）。一時保存用の音声が残っている録音は、その期限までは再生できます
                                • 分析対象を削除したときは、再生用のコピーも削除します。アカウントを削除したときも同様ですが、ほかのオーナーが残す設定にしている分析対象のコピーは残ります
                                • 録音には、ご家族やお子さまの声が含まれます。保護者として、録音に含まれる方の了解を得たうえで選んでください
                                """
                            )

                            PolicySection(
                                title: "10. ユーザーの権利",
                                content: """
                                ユーザーは、自己の個人情報について以下の権利を有します。

                                • 開示請求: 保有する個人情報の開示を請求する権利
                                • 訂正請求: 個人情報の訂正を請求する権利
                                • 削除請求: 個人情報の削除を請求する権利
                                • 利用停止請求: 個人情報の利用停止を請求する権利
                                • データポータビリティ: 個人情報を機械可読形式で受け取る権利

                                これらの請求は、アプリ内の設定画面またはサポート窓口から行うことができます。
                                """
                            )

                            PolicySection(
                                title: "11. プライバシーポリシーの変更",
                                content: """
                                当社は、必要に応じて本ポリシーを変更することがあります。

                                重要な変更がある場合は、アプリ内通知またはメールでお知らせします。変更後の本ポリシーは、アプリ内または本ウェブサイトに掲示した時点から効力を生じるものとします。
                                """
                            )

                            PolicySection(
                                title: "12. お問い合わせ",
                                content: """
                                本ポリシーに関するお問い合わせは、以下の窓口までお願いします。

                                WatchMe Team

                                 メール: support@hey-watch.me

                                 アプリからは、設定画面の「お問い合わせ」からもご連絡いただけます。
                                """
                            )
                        }

                        Text("以上")
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    }
                    .padding()
                }
            }
            .navigationTitle("プライバシーポリシー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(.systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                    .foregroundColor(.primary)
                }
            }
        }
        .preferredColorScheme(.light)
    }
}

struct PolicySection: View {
    let title: String
    let content: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundColor(.primary)

            Text(content)
                .font(.body)
                .foregroundColor(.primary)
                .lineSpacing(4)
        }
        .padding(.bottom, 8)
    }
}

#Preview {
    PrivacyPolicyView()
}
