# Zakat integration

## Assessment and profile

Overview at `/zakat` uses the signed-in user's accessible records, the selected assessment date, and the family reporting currency. Cash at `/zakat/cash` owns depository review, ownership, questions, the Cash estimate, and the Time Machine. Saved Cash settings retain the latest selection and archive previous dated answers. Open historical links with the date in the URL. Pocket remains a current-date planning tool in its saved plan currency.

- Cash uses owned eligible depository balances, dated FX, an 85 g gold Nisab, and a 2.5% lunar-year preview. Its continuous-Nisab Hawl checks use the existing Hijri calendar, verified daily evidence, and review of external inflows.
- Investments use the existing Shafi’i preview. It values trade shares at market value and long-term holdings with attributable eligible assets or the optional 25% proxy for qualifying equities. Reviewed recoverable principal, permissible profit, issuer payment, and position-level Hawl are handled by the existing engine. [Investment methods and sources](investment-zakat.md)
- Properties and vehicles reuse the Shafi’i trade rules, ownership shares, dated valuation and acquisition-purpose review. Personal-use, rental, and operating assets receive their existing treatment. Receipts stay in the underlying cash records. [Asset methods and sources](asset-zakat.md)
- Debts/Loans shows a dated, optional planning comparison using reviewed principal, responsibility and upcoming payment evidence. New reviews are saved by assessment date and legacy reviews remain readable. A debt scenario does not establish a net-of-debt Hawl.

## Aggregation and evidence

`app/models/zakat/cash_snapshot.rb` prepares Cash inputs, gold source, and Hawl for both the web and assistant. `app/models/zakat/combined_assessment.rb` uses those inputs with the existing investment and asset assessments. It applies the gold Nisab to the known plus estimated contribution base. Category contributions show potential Zakat before the shared Nisab check. Missing evidence can leave the estimated total blank.

The contribution base uses investment position keys and property and vehicle account keys. Brokerage cash, dividends, rent, and sale receipts are never added as separate inflows. Unreconciled receipts and duplicate claims remain visible for review. A confirmed internal transfer with the credit already booked and the debit after the assessment date blocks the overall estimate. Other Asset records, including any receivables recorded there, are unresolved. No amount is inferred from account names.

Standalone gold and silver holdings, Crypto, Other Assets, and receivables have no implemented liability engine. The gold quote values the Nisab threshold. Mixed-category and net-of-debt Hawl remain unresolved. The Cash policy is a preview and does not establish a school-approved positive liability. Final payable stays pending for positive assessed wealth, synthetic data, and unresolved cases. A resolved zero applies only to the records assessed in the supported scope.

## Native assistant

The built-in assistant uses the existing OpenCode-compatible native function dispatcher. `get_zakat_report` returns the shared Overview contribution and eligibility data, detailed account evidence, and navigation links. `update_zakat_answer` validates account access, date, supported field, value, and the explicit confirmation flag before saving preferences under a user lock. Changing a Cash answer invalidates its previous Hawl confirmation. These tools do not change ledger entries or security data.

Keep provider settings in the local environment or deployment secrets. See the [AI configuration guide](hosting/ai.md). Supply the demo password separately.

## Verify and submit

1. Use the existing demo database. Keep Rails tests in the test environment. Run `bin/rails test` and the relevant system tests in `test/system` for Cash, Investments, Assets, Debts, and Pocket.
2. In the browser, sign in to the demo and open the March 6, 2025 Overview. Verify the dated links, the **$462.50** investment estimate, the Cash Time Machine, and the Pocket and Debt screens. Ask the assistant for the same dated report.
3. Submit the verified commit from `feature/zakat` with demo access instructions and the known limitations above. Publish the branch or merge to main only after approval. Do not bundle database dumps, provider configuration, or credentials.
