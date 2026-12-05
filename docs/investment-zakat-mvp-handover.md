# Investment Zakat MVP handover

The demo answers one question. **How much could my investments contribute to this year's Zakat, based on the records Sure has?** The estimate is partial if an item is unresolved. The shared dashboard compares the dated contribution base with the minimum wealth threshold (Nisab) and shows unresolved owner eligibility.

## Scope and rules

Shafi’i is the implemented profile. The contemporary policies have their own sources. Examples assume full ownership, a qualifying lunar holding period (Hawl), and no issuer payment. Apply the ownership percentage to the basis before the 2.5% rate.

| Supported investment | Basis and example |
| --- | --- |
| Shares bought for resale | Dated market value. **$10,000 × 2.5% = $250**. [IIFA Resolution 28](https://iifa-aifi.org/en/33247.html) |
| Shares bought for returns | Eligible company assets attributable to the position. **$4,000 × 2.5% = $100**. Verified zero underlying assets moves retained income to the Cash assessment. [IIFA Resolution 121](https://iifa-aifi.org/ar/2093.html) · [Jordan Iftaa ruling](https://www.aliftaa.jo/fatwa/3279) |
| Eligible direct shares missing issuer figures | Optional contemporary proxy for long-term holdings. **$10,000 × 25% × 2.5% = $62.50**. [NZF stocks and shares](https://nzf.org.uk/knowledge/zakat-on-stocks-and-shares/) |
| Equity fund with verified exposure | Apply the equity method to verified composition and purpose. **$4,000 in attributable eligible assets × 2.5% = $100**. This is an application of the share rule by look-through. [IIFA Resolution 28](https://iifa-aifi.org/en/33247.html) |
| Qualifying deposit | Recoverable principal plus permissible profit. **($1,000 + $50) × 2.5% = $26.25**. [Jordan Iftaa ruling on deposits](https://www.aliftaa.jo/en-fatwas/3165/rss.aspx) |
| Conventional bond and verified bond fund | Recoverable principal excluding interest. A fund needs a reviewed allocation to the units. **$2,000 × 2.5% = $50**. [IIFA Resolution 1](https://iifa-aifi.org/en/32192.html) · [NZF ruling on bonds](https://nzf.org.uk/knowledge/is-zakat-due-on-a-bonds-and-treasury-bills/) |

A dated issuer statement confirming full payment for the same owner, position, and period produces **$0 remaining contribution**. A verified holding period ending after the assessment date also produces **$0 for that date**. Unknown amounts remain blank. [IIFA Resolution 28](https://iifa-aifi.org/en/33247.html) · [Shafi’i trade valuation and Hawl](https://www.islamweb.net/amp/ar/fatwa/7609/)

**Outside scope:** Mixed funds, most restricted retirement and education plans, trusts, insurance, Sukuk, private equity, metals, crypto, shorts, and unclassified instruments need separate rules or evidence. An account name, ticker, quote, or tax cost lot cannot establish contractual entitlement. Overview flags brokerage cash and retained dividends for reconciliation to underlying balances.

## Calculation workflow

1. The controller checks preview access, validates the date, and loads the signed-in user’s saved answers and evidence.
2. Assessment scopes accounts to the viewer. It loads dated balances, positions, and linked receipts. Classification uses instrument metadata and documented issuer identifiers to choose a strategy or show a review state.
3. Valuation uses observed quotes no later than the assessment date and dated FX. It rejects stale, provisional, or split-crossing quotes. Sure’s existing market-data sync supplies the stored rows. Sure can reuse confirmed bond cost when the recorded quantity, cost, and currency still match.
4. ReportedEvidence validates optional dated inputs. Rules compares a known Hawl end date to the assessment date. If no exact date is known, the user can confirm from their records that the period was complete on that date. Account age and acquisition history alone cannot establish eligibility.
5. Rules returns the eligible basis, contribution, and status. Assessment totals available contributions while keeping unresolved assets visible. Saving an answer or reopening after sync recalculates the estimate and charts.

**User inputs:** Beneficial ownership, why eligible shares were bought, optional estimate preference, and dated evidence Sure cannot infer. This may include issuer payment, fund composition, principal, permissible profit, and the holding period. Copy the position-level figure before applying personal ownership.

**Automatic inputs:** Positions, balances, linked dividend receipts, dated prices and FX, confirmed recorded bond cost, and evaluation of a confirmed Hawl end date. Sure does not authenticate transcribed statements or ingest complete official issuer accounts in this preview.

## Files and storage

| Files | Responsibility |
| --- | --- |
| app/models/investment_zakat/assessment.rb, classification.rb, valuation.rb | Dated assessment, instrument strategy, market valuation, and FX |
| app/models/investment_zakat/rules.rb, reported_evidence.rb | Basis, rate, statuses, eligibility and statement inputs |
| app/controllers/investment_zakats_controller.rb, config/routes.rb | Preview route, date validation, and authorized saves |
| app/views/investment_zakats/, config/locales/views/investment_zakats/en.yml | Summary, questions, evidence fields, cards, formulas, and charts |
| app/javascript/controllers/investment_zakat_editor_controller.js, investment_zakat_evidence_controller.js | Saved-answer editor, cancel behavior, and showing only applicable evidence fields |
| test/models/investment_zakat/, test/controllers/investment_zakats_controller_test.rb, test/system/investment_zakat_test.rb | Calculations, validation, persistence, and browser verification |

No migration or new table. Answers and evidence are stored in user preferences under investment_zakat by ISO assessment date. Saves use a row lock. The module reads existing holdings, balances, entries, security prices, and exchange-rate tables.

## Cash and shared dashboard integration

- Build an InvestmentZakat::Assessment with the viewer, date, supported profile, and any authoritative evidence. Use each decision’s status and source to distinguish assessed contributions, estimates, and unresolved positions.
- Aggregate by beneficial owner, assessment date, and contribution key. Apply shared Nisab and final eligibility there. Preserve the profile boundary and avoid counting both the enclosing account balance and its component positions.
- Overview flags cash_contributions and income_receipts for review and excludes them as separate additions. See the [integration guide](zakat-integration.md).

## Demo and limits

- Enable Preview Features in Settings → Preferences, then open Portfolio → Investment Zakat. In the isolated local demo, select [March 6, 2025](http://127.0.0.1:3000/investment_zakat?date=2025-03-06). Expand **Calculation and sources** for the **$62.50** long-term share estimate. The demo bond has a **$50** contribution from **$2,000** of synthetic recoverable principal.
- Set the demo bond’s confirmed holding-period end date to March 7 and save. The bond shows **$0** on March 6 and explains why. Restore March 6 afterward. Use the isolated demo for edits.
- Missing statements, rates, or prices and unsupported wrappers can keep a final amount pending. Automated trade-capital and gains tracing, official issuer-payment verification, mixed-fund look-through, and continuous cross-category Hawl are outside the MVP.

[Detailed feature notes](investment-zakat.md)
