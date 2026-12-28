//
//  TermsOfServiceView.swift
//  ios_watchme_v9
//
//  Generated from the website's page (web_marketing/app), which is the source of the text.
//  Do not edit the wording here: change the site's page and generate again
//  (platform/scripts/policy_to_swift.py).
//

import SwiftUI

struct TermsOfServiceView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Color(.systemBackground).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("制定日: 2026年11月15日 / 最終更新日: 2026年12月25日")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text("この利用規約（以下「本規約」といいます）は、WatchMe Team（以下「当社」といいます）が提供するアプリケーション「WatchMe」（以下「本アプリ」といいます）の利用条件を定めるものです。本アプリを利用する方（以下「利用者」といいます）は、本規約とプライバシーポリシーに同意したうえで本アプリを利用するものとします。")
                            .font(.body)
                            .foregroundColor(.primary)
                            .padding(.bottom, 10)

                        Group {
                            TermsSection(
                                title: "第1条（本アプリの内容）",
                                content: """
                                本アプリは、利用者が録音した音声を分析し、文字起こし、会話の指標、出来事（叱る・褒める・笑う などの回数）、分析の文章などを表示するサービスです。分析の結果は、レポートを表示するサイト（https://app.hey-watch.me）でも閲覧・印刷できます。

                                本アプリの分析は、医療的な診断・治療・予防を目的とするものではなく、医師その他の専門家の判断に代わるものではありません。健康や発達について気になることがある場合は、専門家にご相談ください。
                                """
                            )

                            TermsSection(
                                title: "第2条（アカウント）",
                                content: """
                                • 利用者は、Apple アカウント、Google アカウント、またはメールアドレスでアカウントを登録して本アプリを利用できます。
                                • アカウントを登録しなくても、サンプルモードで架空の人物の分析結果を見ることができます。サンプルモードでは録音や設定の変更はできません。
                                • 利用者は、自己の責任でアカウントの情報を管理するものとし、第三者に利用させてはなりません。
                                • 13歳未満の方は、自分でアカウントを作ることはできません。お子さまの声や情報は、保護者である利用者が登録・録音してください。
                                """
                            )

                            TermsSection(
                                title: "第3条（録音およびコンテンツの取り込み）",
                                content: """
                                • 利用者は、録音に含まれるご家族やお子さまなど、その場にいる方の了解を得たうえで録音するものとします。
                                • お子さまを録音・登録する場合は、その保護者として、またはその保護者の同意を得て行うものとします。
                                • 他人のプライバシーを侵害する目的、または法令に反する方法で録音してはなりません。
                                • 利用者は、自ら権利を保有しているか、必要な許可を得ている音声、動画、画像その他のコンテンツのみを、本アプリに取り込むことができます。
                                • 利用者は、コンテンツに含まれる方のプライバシーを尊重し、本アプリによる分析、保存および外部サービスへの送信について、必要な同意を事前に得るものとします。
                                """
                            )

                            TermsSection(
                                title: "第4条（分析対象の共有）",
                                content: """
                                本アプリでは、1人の分析対象を複数のアカウントで共有できます。共有を受けたアカウントは、その分析対象の録音と分析結果を閲覧できます。利用者は、共有する相手を自己の責任で選ぶものとします。
                                利用者は、録音や分析結果を他の利用者と共有する場合、共有に必要な権利および関係者の同意をあらかじめ確保するものとします。
                                """
                            )

                            TermsSection(
                                title: "第5条（データの取扱い）",
                                content: """
                                当社は、利用者のデータをプライバシーポリシーに従って取り扱います。音声の保存期間、外部サービスへの送信、以前の研究協力の取りやめ、アカウントの削除については、プライバシーポリシーに定めるとおりとします。
                                利用者が本アプリに登録または取り込んだコンテンツの権利は、利用者または正当な権利者に帰属します。利用者は、当社が本サービスの提供に必要な範囲に限り、当該コンテンツを保存、複製、変換、分析し、プライバシーポリシーに定める外部サービスに送信することを許諾するものとします。
                                """
                            )

                            TermsSection(
                                title: "第6条（料金と利用の制限）",
                                content: """
                                本アプリは、現在無料で提供しています。当社は、サービスを安定して提供するため、1回の録音の長さと、録音できる時間に上限を設けています。無料で録音できる時間は、アカウントの登録時に一度だけ付与し、使い切った後に戻ることはありません。上限と残りの時間は、アプリ内に表示します。上限は変更することがあります。有料の機能を設ける場合は、事前にお知らせします。
                                """
                            )

                            TermsSection(
                                title: "第7条（禁止事項）",
                                content: """
                                利用者は、以下の行為をしてはなりません。

                                • 法令または公序良俗に反する行為
                                • 他人の権利・プライバシーを侵害する行為
                                • 本アプリのサーバーやネットワークに過度な負荷をかける行為、不正にアクセスする行為
                                • 本アプリを解析・改変する行為、または本アプリの仕組みを不正に利用する行為
                                • 他人になりすます行為
                                • その他、当社が不適切と判断する行為
                                """
                            )
                        }

                        Group {
                            TermsSection(
                                title: "第8条（利用の停止）",
                                content: """
                                当社は、利用者が本規約に違反した場合、事前の通知なく、本アプリの利用の停止またはアカウントの削除を行うことがあります。
                                """
                            )

                            TermsSection(
                                title: "第9条（サービスの変更・中断・終了）",
                                content: """
                                当社は、本アプリの内容を変更し、または提供を中断・終了することがあります。終了する場合は、可能な範囲で事前にお知らせします。
                                """
                            )

                            TermsSection(
                                title: "第10条（退会）",
                                content: """
                                利用者は、アプリ内の設定画面からいつでもアカウントを削除できます。削除されるデータは、プライバシーポリシーに定めるとおりです。
                                """
                            )

                            TermsSection(
                                title: "第11条（保証の否認と免責）",
                                content: """
                                • 当社は、分析の結果が正確であること、利用者の目的に適合することを保証しません。分析は AI を用いて自動で行うため、誤りを含むことがあります。
                                • 当社は、本アプリの利用によって利用者に生じた損害について、当社の故意または重大な過失による場合を除き、責任を負いません。
                                • 消費者契約法その他の法令により当社の責任が認められる場合でも、当社の責任は、当社の故意または重大な過失による場合を除き、利用者に現実に生じた通常の損害に限ります。
                                """
                            )

                            TermsSection(
                                title: "第12条（規約の変更）",
                                content: """
                                当社は、必要に応じて本規約を変更することがあります。重要な変更がある場合は、アプリ内通知またはメールでお知らせします。変更後の本規約は、アプリ内または本ウェブサイトに掲示した時点から効力を生じるものとします。
                                """
                            )

                            TermsSection(
                                title: "第13条（準拠法と管轄）",
                                content: """
                                本規約は日本法に準拠します。本アプリに関して紛争が生じた場合は、当社の所在地を管轄する地方裁判所を第一審の専属的合意管轄裁判所とします。
                                """
                            )

                            TermsSection(
                                title: "第14条（お問い合わせ）",
                                content: """
                                WatchMe Team

                                 メール: support@hey-watch.me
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
            .navigationTitle("利用規約")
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

struct TermsSection: View {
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
    TermsOfServiceView()
}
