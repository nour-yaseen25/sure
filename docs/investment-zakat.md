# Investment Zakat preview

For the presentation walkthrough, scope and integration checklist, see the [MVP handover](investment-zakat-mvp-handover.md).

Enable Preview Features under Settings → Preferences, then open Portfolio → Investment Zakat. Choose an assessment date and confirm how much you own and why you acquired the shares. Selecting a bulk option applies it on Save to eligible unanswered positions. Mixed portfolios retain individual answers. The page reports how many positions the bulk choice filled, including when none matched. Answers are saved per date and user.

The breakdown groups known position and balance values into assessed wealth, confirmed non-zakatable wealth, and wealth awaiting assessment. Unknown-price assets without a usable balance cannot be shown as monetary values. The trend uses up to five earlier dates with saved answers plus the date on screen. Each point is recalculated from that date’s holdings, prices, exchange rates, and answers. Dates with incomplete calculations are labeled in the chart’s accompanying list. There is no plotted zero or line across dates with no estimate, and a partial estimate is still provisional.

The reported save reached Rails and stored ownership and the estimate preference. The same request submitted a bulk long-term purpose, but none of the dated positions qualified for a stock-purpose selection. The save now reports how many positions received the bulk answer. Invalid shares show an error and retain the previous answers. The page disables Turbo snapshot caching so returning to a date renders the answers currently stored for it.

## Rules and examples

| Category | Basis before shared eligibility checks |
| --- | --- |
| Direct shares bought for resale | Dated market value × beneficial share. A position worth 10,000 with 60% ownership contributes a 6,000 basis and a potential 150 at 2.5%. |
| Direct shares held for returns | Verified zakatable company assets already attributable to the position × beneficial share. A fully owned attributable basis of 1,200 yields 30 at 2.5%. |
| Optional NZF equity estimate | Market value × 25% × beneficial share for confirmed long-term direct shares with missing company data. A fully owned 10,000 position yields a 2,500 basis and 62.50 at 2.5%. |
| Company verified to have no zakatable assets | The share principal contributes zero. Linked dividend receipts carry individual receipt dates for assessing retained income. |
| Company payment on the owner's behalf | Full, sourced coverage for the same shareholder, position, and period yields zero personal contribution. Partial coverage requires review. |
| Equity funds and ETFs | The service accepts the equity method with verified equity composition. Mixed composition requires review. |
| Qualifying deposits | Verified recoverable principal + permissible returns. A principal of 1,000 and permissible returns of 25 yield 1,025 before ownership adjustment. |
| Conventional bonds | Verified recoverable principal. A principal of 1,000 with interest of 25 yields 1,000 before ownership adjustment. Recoverability must be verified under the applicable receivable rules. |
| Uninvested brokerage cash | Dated cash balance in its native currency and the separately confirmed beneficial ownership fraction, for shared aggregation. |

[IIFA Resolution 28](https://iifa-aifi.org/en/33247.html) supplies share valuation and company-payment guidance. [IIFA Resolution 121](https://iifa-aifi.org/ar/2093.html) distinguishes unavailable issuer data from a company verified to have no zakatable assets. [Jordan Fatwa 3279](https://www.aliftaa.jo/fatwa/3279) discusses resale shares and shares held for returns. [NZF’s guidance](https://nzf.org.uk/knowledge/zakat-on-stocks-and-shares/) supplies the optional contemporary proxy.

[Islamweb Fatwa 7609](https://www.islamweb.net/amp/ar/fatwa/7609/) describes Shafi’i trade valuation, continuing original capital, and separate Hawl for realized profit in the cited preferred view. The service accepts a verified Hawl anniversary. Automatic tracing of partial sales, transfers, reinvestment, realized profit, and retained income is pending. An account opening date or a tax cost lot alone cannot establish Hawl.

[IIFA Resolution 143](https://iifa-aifi.org/ar/2171.html) distinguishes restricted investment accounts, insurance, security deposits, and end-of-service benefits. [IIFA’s debt resolution](https://iifa-aifi.org/en/32192.html) discusses receivable recoverability. Its [bond resolution](https://iifa-aifi.org/en/32428.html) and [Sukuk resolution](https://iifa-aifi.org/en/32984.html) distinguish contract and asset forms. [NZF’s metal guidance](https://nzf.org.uk/knowledge/zakat-on-gold-silver-jewellery/) discusses investment metal and school differences. Retirement, insurance, trusts, Sukuk, private equity, metals, and crypto remain review categories pending suitable strategies and evidence.

## Data and integration

InvestmentZakat::Assessment takes a viewer, valuation date, profile, and optional scoped evidence. Shafi’i is the implemented profile. Hanafi, Maliki, and Hanbali identifiers are reserved and return unsupported decisions. The preview has no global profile or Nisab setting.

The shared engine should supply verified Hawl dates and aggregate by beneficial owner. Deduplicate position and cash contributions using the supplied contribution keys within the owner and assessment date. The result carries market quote and FX dates, methodology, status, and evidence source. Treat dividend receipts as dated evidence for the cash calculation. Adding them on top of brokerage cash can double count the same income. The preview never finalizes a payable total.

Use an account ID to pass the beneficial share as a decimal fraction. Use Assessment.position_key(account_id, security_id) for a confirmed purpose and position evidence. Evidence amounts must be in the family's report currency and must already be allocated to the position before the beneficial share is applied.

- Equity uses hawl_due_on, company_payment, and company_payment_source. Long-term shares additionally accept zakatable_assets and source. An income-only treatment requires no_zakatable_assets in addition to a verified zero amount.
- Equity funds additionally require equity_composition_verified. Funds with non-equity components need separate treatment.
- Deposits and bonds require recoverable, principal, source, and hawl_due_on. Deposits also require the verified permissible_returns amount. For account-level assessment, supply wrapper_verified and the evidence under the account ID.

Future shared Nisab policies can use the monetary value of a sourced gold weight, a sourced silver weight, or the lower valuation where the selected jurisprudential policy permits it. The benchmarks derive from historical gold and silver thresholds. Published gram equivalents and the treatment of combined wealth differ. A lower valuation is a policy choice whose applicability must be verified, including for a Shafi’i profile. [NZF threshold discussion](https://nzf.org.uk/knowledge/todays-nisab-rates/)

The preview recalculates on each view from stored data, without writing financial records or calling providers. Holdings and balances must match the selected date. Prices must be observed quotes dated on or up to four calendar days before the assessment, with no intervening split. For a foreign quote, the preview prefers a positive rate directly into the family currency. If unavailable, it can convert through the account currency when both positive legs are stored for the assessment date. Sure's importer can carry forward FX reference rates onto non-publishing days. An assessment-date database row does not guarantee a newly observed reference rate on that day. Missing or conflicting snapshots, stale prices, shorts, and synthetic cash overlap require review. The four-day limit is a data freshness policy.

### Provider refresh verification

This local installation resolved Yahoo Finance for securities and Frankfurter for FX. The configured Twelve Data FX provider was unavailable and Sure used its Frankfurter fallback. Public live adapter probes on December 4, 2026 returned an AAPL quote and a EUR/USD rate dated that day. The probes passed only public sample identifiers.

Sure's account sync imports prices before rates for the affected account. The Sidekiq market-data schedule is configured for weekdays at 22:00 UTC in this installation. Its global import job returns immediately in development, even with the setting enabled. The account import path is available in development. Ordinary refresh fills missing and provisional quotes and preserves existing observed quotes. The isolated regression exercised the real account importer with controlled provider responses, then ran an explicit quote refresh and FX refresh. Successive assessments reported no quote, then 5.00, 6.00, and 6.75 in provisional Zakat. The Zakat page reads the new rows on its next request. It does not poll or initiate a refresh. [Frankfurter documentation](https://frankfurter.dev/)

There are no new API keys or providers. Sure's existing sync pipeline supplies stored financial data. Automated issuer statement ingestion, fund look-through, metal spot prices, Hawl tracing, and issuer-payment verification remain pending. Trusted internal evidence takes precedence over figures transcribed in the preview.

The SEC’s keyless EDGAR Company Facts API covers standardized financial disclosures from SEC filers. A filing needs a separate interpretation step before it can substantiate zakatable assets. The SEC’s quarterly Form N-PORT data covers a subset of US-registered funds and excludes money market funds. Neither source provides complete international, date-specific coverage, so this preview does not treat either as an automated evidence source. [EDGAR API](https://www.sec.gov/search-filings/edgar-application-programming-interfaces) · [Form N-PORT data](https://www.sec.gov/data-research/sec-markets-data/form-n-port-data-sets)

## Files and verification

- app/models/investment_zakat contains classification, valuation, rules, and assessment.
- The investment_zakats controller, view and English locale provide the preview. The portfolio view and routes add its entry point.
- The model and controller tests cover rules, authorization, date validation, and guided classification.
- No migration is required.

The pre-change investment regression baseline passed with 307 tests and 1,571 assertions.

### Dated calculation evidence

The existing investment cards accept a dated statement or reviewed calculation for the five categories implemented by the rules engine. Amounts are entered in the account currency and converted using Sure’s dated FX records. Protection against treating missing FX as parity also applies to statement evidence. Ordinary answer edits preserve evidence. Evidence applies to the selected date and position only, and does not alter holdings, transactions, or balances.

| Position | Inputs and formula | Ruling or policy |
| --- | --- | --- |
| Direct shares bought for resale | Dated market value × ownership share × 2.5%, subject to the holding-period and issuer-payment checks | [IIFA Resolution 28](https://iifa-aifi.org/en/33247.html) |
| Direct shares held for returns | Reported eligible assets attributable to the position × ownership share × 2.5%. Optional fallback for eligible direct shares uses 25% of market value as the basis | [IIFA Resolution 121](https://iifa-aifi.org/ar/2093.html), [NZF equity estimate](https://nzf.org.uk/knowledge/zakat-on-stocks-and-shares/) |
| Verified equity fund | Apply the direct-share method to verified equity exposure. A long-term holding needs the eligible assets attributable to its units. Mixed or unverified exposures do not use this path | Application of [IIFA Resolution 28](https://iifa-aifi.org/en/33247.html) by look-through |
| Deposit | (Recoverable principal + verified permissible profit) × ownership share × 2.5%. The account-level path also requires confirmation of the terms | [Jordan Iftaa ruling on deposited funds](https://www.aliftaa.jo/en-fatwas/3165/rss.aspx) |
| Direct bond | Recoverable principal × ownership share × 2.5%. A confirmed dated Sure cost basis may supply principal, excluding interest | [NZF bonds and treasury bills](https://nzf.org.uk/knowledge/is-zakat-due-on-a-bonds-and-treasury-bills/), [IIFA Resolution 1](https://iifa-aifi.org/en/32192.html) |
| Verified bond fund | Recoverable principal attributable to the holding × ownership share × 2.5%, using the reviewed allocation rather than ETF market value or published face amounts | Application of [IIFA Resolution 1](https://iifa-aifi.org/en/32192.html) to the verified recoverable component |

The evidence fields record user-reported facts and their source labels. They do not authenticate the documents. A confirmed future holding-period end date or verified full payment on the holder’s behalf yields a zero contribution. A reported partial payment requires further review. For BND, get a dated, reviewed allocation of recoverable principal for the units owned. An issuer holdings list or a quoted unit price is insufficient. For a complex account outside the supported categories, retain dated contractual terms and seek a reviewed calculation specific to the account before using a numerical figure. The preview leaves these investments unresolved and never uses a generic percentage to fill the gap.

The improved preview separates dated investment balances, assessed wealth, provisional Zakat, outstanding items, and the final payable status. Crypto accounts are outside this assessment. Portfolio uses current balances for visible accounts included in reports and in the viewer’s finance scope. Investment Zakat uses the viewer’s accessible investment accounts, including accounts hidden from reports. Portfolio can include crypto and recent FX. Investment Zakat accepts dated investment snapshots and exact-date FX and shows cash separately for future aggregation.

An explicitly confirmed ownership default applies to accounts with no individual answer. Enter a different percentage to override it or mark an account for review. Portfolio purpose defaults still apply only to eligible positions with no individual purpose.

The purpose section shows saved trading and long-term counts for the selected date. The bulk purpose control appears only while eligible positions remain unanswered. Dates without eligible positions omit purpose and estimate inputs and preserve any stored estimate preference. A save preserves existing purpose and direct-share confirmations when synchronization temporarily makes a dated holding unavailable.

The assessment separates remaining answers from records Sure can retrieve through sync and evidence the preview cannot verify. The user can explicitly reuse the nearest earlier saved purposes for recognized direct shares in the same account. This applies only to blank purposes and requires the user to confirm that the reason for buying the shares was the same on the selected date. It never carries ownership percentages, instrument confirmations or the estimate setting forward. Individual and bulk choices on the current form take precedence.

The guided question panel collects bulk answers and individual exceptions. Saved ownership, purpose and estimation preferences each have a separate pencil editor. **Save changes** submits only that answer and recalculates the selected date. **Cancel** resets that editor without a request. Investment cards show value, assessed wealth and contribution separately, and keep source and formula details collapsed. Quote details include the stored unit price, quote age relative to assessment, relevant FX rate and local record timestamps. The current price and FX tables do not persist provider identity per row, so the interface does not assign provider names to historical records.

### December 4, 2026 account audit

The five investment accounts have no stored account subtype. The assessment does not infer contractual terms from their names.

- Charles Schwab Brokerage, Fidelity Roth IRA and Vanguard UK ISA each have a dated BND quote. Vanguard publishes the fund's underlying securities, including market value, face amount and coupon, but those fields alone do not establish the owner's qualifying recoverable principal and Hawl. The three brokerage cash contributions are separately awaiting the deferred Cash assessment. [Vanguard BND portfolio](https://advisors.vanguard.com/investments/products/bnd/vanguard-total-bond-market-etf)
- Fidelity HSA Investment had no December 4 balance or holdings snapshot. Its latest balance on or before that date was October 1. A public quote cannot restore a dated account balance or establish ownership of positions. A dated custodian snapshot supplied through Sure's existing import or sync is required.
- Vanguard 401(k) had a zero December 4 USD balance and no dated holdings. It contributed no outstanding row. A positive entitlement cannot be inferred from the account name.
- One local provider probe returned a December 4 BND quote of USD 70.91000366210938 through Yahoo Finance and EUR/USD of 1.0829 through Frankfurter. AAPL and MSFT requests did not return data in that probe. These public sample lookups did not update original records.

The isolated local demo uses March 4, 2025. It shows $250.00 for fully owned trading shares, $100.00 for jointly owned trading shares at 40%, and an estimated $62.50 for long-term shares. The combined provisional amount is $412.50. For March 3, 2025 it is $371.25. Brokerage cash is displayed separately. Some demo assets require further evidence, so the final amount remains pending. Automated browser fixtures supply trusted internal evidence for supported deposit, bond, bond fund, and equity fund calculations.

Security classification uses stored class and subclass first where applicable, with conservative fund-name recognition and an issuer-backed identification for Vanguard BND. BND is matched by Nasdaq listing or the Vanguard fund name as well as its ticker. The fund is held for review unless dated underlying composition, recoverable principal, and Hawl evidence are available. The NZF direct-equity proxy is unavailable for bond funds. [Vanguard BND](https://investor.vanguard.com/investment-products/etfs/profile/bnd)

The final Docker regression run passed with 841 tests and 6,146 assertions, with no failures, errors, or skips. It covered the new Zakat models and workflow and the existing investment, portfolio, account, transaction, holdings, and balance suites. RuboCop and ERB lint passed on the changed feature files. The full repository and browser system suites were outside this run.

After the interface improvements, a combined regression passed with 643 tests and 4,963 assertions. After the refresh and FX changes, 277 tests and 1,095 assertions passed, including the Yahoo/Frankfurter-style provider-to-valuation regression and two isolated Chromium workflows. Both runs had zero failures, errors, or skips.
