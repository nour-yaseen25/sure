# Property & Vehicle Zakat preview

Open **Property & Vehicle Zakat** from Portfolio or visit `/asset_zakat`. The assessment uses the viewer's accessible Property and Vehicle accounts, including archived history in Sure's historical scope. The latest earlier answers can supply ownership, acquisition purpose, acquisition method, and the Hawl start of qualifying trading capital. Changes apply from the selected date. Trade status, appraisals, and receipts remain specific to the date on which they were entered. Bulk answers fill blanks. Account access and beneficial ownership are separate.

## Rules and sources

| Scenario | Shafi‘i preview |
| --- | --- |
| Personal-use home, land, vehicle, or operational asset | The asset contributes zero, including when it is subsequently offered for sale. A realized receipt can be passed to Cash. |
| Rental property or vehicle | The asset contributes zero. Confirmed rent receipts are dated Cash evidence. The ruling on rental real estate is applied to the rental vehicle's capital value by analogy. |
| Bought or acquired by qualifying exchange with trade intention at acquisition | If still held for trade and the applicable lunar year has ended, use the assessment-date **as-is fair market value × beneficial ownership share**. Potential contribution is **2.5%** of that basis. |
| Inheritance or gratuitous gift | The acquisition does not qualify as a trading exchange, even if the recipient plans to sell. A compensated transaction, mixed intent, or a later qualifying acquisition requires separate review. |
| Trade asset taken out of trade for own use | Trade treatment stops. A later intention alone does not restart it. |
| Agricultural land | Land can qualify as trade inventory under the same acquisition rules. Agricultural produce belongs in a separate assessment with its own conditions and rates. |
| Under construction for sale | Use the value at the qualifying assessment date in the condition the property was in then. Use a dated as-is appraisal if the ledger or provider record values a finished property or has an unknown valuation basis. |
| Loans, mortgages, and financing | The asset calculation uses gross qualifying value. Loans and their balances remain available to a future Liabilities assessment. |

- [IIFA Resolution 2 (2/2)](https://iifa-aifi.org/ar/1560.html) exempts the capital value of rented non-agricultural property and applies a quarter of one-tenth to qualifying rent after Hawl. [Jordan Iftaa Fatwa 570](https://aliftaa.jo/QuestionPrint.aspx?QuestionId=570) describes the rent period from receipt. Receipts alone do not establish what remains in Cash or meets the conditions.
- [Jordan Iftaa Fatwa 3712](https://www.aliftaa.jo/research-fatwas/3712/Articles) describes valuing inventory at the market price at the end of the lunar year, aggregation with qualifying trading money, exemptions for operational assets, and treatment of debts. [Fatwa 3173](https://aliftaa.jo/fatwa/3173/) addresses property under construction.
- [Dorar, intention at acquisition](https://dorar.net/feqhia/2174/المبحث-الأول-نية-التجارة-عند-التملك) cites al-Nawawi's *al-Majmuʿ* 6:48 and al-Shirbini's *Mughni al-Muhtaj* 1:398. It documents the Shafi‘i acquisition-intention requirement and differing views on later intention. [The related discussion of actual trade](https://dorar.net/feqhia/2176/) addresses the qualifying transaction.
- [ZATCA's Fiqh of Zakat Estimation, book discussion of Nisab during Hawl](https://zatca.gov.sa/en/MediaCenter/Publications/Documents/Fiqh%20of%20Zakat%20Estimation%20Book-En.pdf#page=70) discusses the Shafi‘i and Maliki end-of-Hawl treatment of inventory and the differences with other schools. [Al-Shafi‘i, *al-Umm*, Book of Zakat](https://ilmtest.io/browse/umm-shai/T297?view=translation) discusses continuity where goods are acquired with qualifying money or inventory. The preview calculates the anniversary from the confirmed start of acquisition or the earlier Hawl of reused qualifying capital using Sure's civil Hijri calendar. This calendar can differ from local moon sighting. The opening date may be accepted explicitly as acquisition evidence when no earlier Hawl carries over. Existing confirmed completion dates continue to apply.
- [Egyptian Dar Al-Ifta Fatwa 5341](https://dar-alifta.org/ar/fatwa/details/15928) explains the relied-upon Shafi‘i position that debts do not prevent Zakat. It also describes Hanafi, Maliki, and Hanbali debt treatments and their qualifications. The application reports other profiles as unsupported in this calculation.

Figures are provisional until a shared assessment checks the beneficial owner's combined qualifying wealth against the applicable Nisab at the end of Hawl. Missing values remain unknown. A zero shown for an exempt asset or incomplete Hawl is an asset-specific result.

## Valuation and automatic refresh

| Source | Coverage and credential | Use in this assessment |
| --- | --- | --- |
| [RentCast](https://developers.rentcast.io/reference/property-valuation) | Current US estimates for supported properties. `RENTCAST_API_KEY` or existing admin setting. | Confirm an assessment-date estimate when it reflects fair market value. |
| [Realie](https://docs.realie.ai/api-reference/feature-key) | US property data, including AVM where available. `REALIE_API_KEY` or existing admin setting. | Sure falls back to tax-assessed market value and the historical record does not distinguish them. Use a separate appraisal for trade calculation. |
| [Chimnie](https://docs.chimnie.com/operations/commercialUprnGet) | UK/GBP property lookup by UPRN in Sure. `CHIMNIE_API_KEY` or existing admin setting. | Confirm an assessment-date estimate when it reflects fair market value. |
| [TerraScoutX](https://terrascoutx.com/developers/) | US indexed parcels and assessor records. `TERRASCOUTX_API_KEY` or existing admin setting. | Display the tax-roll value as a recorded reference. Trade calculation requires a separate appraisal. |
| Vehicle market providers | [J.D. Power Consumer Pricing](https://www.jdpower.com/business/consumer-pricing-api/) offers pricing and historical data through a commercial API. [Edmunds](https://developer.edmunds.com/) offers dealer/partner API access. [Kelley Blue Book](https://www.coxautoinc.com/terms/wp/uploads/sites/3/Kelley-Blue-Book-InfoDriver%E2%80%93Sublicense-for-Consumer-Facing-Websites-Additional-Terms.pdf) licenses values keyed by vehicle, market, mileage and date. | Vehicle assessments use confirmed recorded values or a user-supplied appraisal. No new provider, credentials, or private-data transfer is needed. |

Property estimates are read from existing ledger entries produced by Sure's property import or refresh job. This preview makes no provider requests. Provider attribution uses Sure's persisted valuation labels. Dates for provider values represent when Sure captured the figure, with the true underlying observation date unavailable when the provider does not supply it. A failed sync leaves the earlier evidence visible with its actual date.

Opening anchors, carried values, and calculated balance rows can explain recorded wealth. Trade calculations automatically use suitable same-date market observations. Enter an appraisal under Market value when an observation is unavailable or unsuitable for the asset's condition. Foreign amounts use positive rates recorded for the exact assessment date and remain pending without that rate. The donut shows eligible trade wealth, exempt assets, other owners' known shares, and unresolved recorded amounts. Missing amounts have no slice. An assessment appraisal does not edit the ledger. The assessment recalculates after a save or reload.

## Integration contract

- `AssetZakat::Assessment#contributions` returns exact decimal wealth and potential contribution in family currency, keyed by `[owner_id, date, :trade_asset, account_id]`. Check combined Nisab once in the shared engine. The trade calculation only returns positions with a confirmed qualifying purpose, acquisition and Hawl, an explicit beneficial share, and usable value.
- `cash_evidence` returns native currency, gross inflow, transaction entry ID, receipt date, attributed asset, viewer/owner ID, and confirmed share when available. Users can explicitly identify existing rent or sale transaction entries. Accessibility, inflow direction, date, pending state, transfers, exclusions, and split parents are checked at read time. Conflicting claims for the same entry are withheld for reconciliation. Cash should treat receipts as evidence keyed by entry ID and use the relevant cash balance once.
- Financial records remain authoritative. The assessment re-reads accounts, assets, valuations, balance history, FX and confirmed receipt entries on every request. It writes only user assessment preferences. Loan principal and payments are excluded from contributions and receipt evidence. Cash, Crypto, Gold/Silver, Investment, and Liabilities retain their own calculation paths.

## Numerical verification cases

| Scenario | Expected potential asset contribution |
| --- | ---: |
| Personal home, USD 100,000 | USD 0 |
| Rental property, USD 100,000 | USD 0 |
| Trading property, USD 100,000, 100% / 50% owned | USD 2,500 / USD 1,250 |
| Personal vehicle, USD 20,000 | USD 0 |
| Trading vehicle, USD 20,000 | USD 500 |
| Business-use vehicle | USD 0 |

The model, controller, and browser tests use separate test fixtures. System tests cover dated saves, responsive layouts, themes, and automatic recalculation after a recorded valuation changes.
