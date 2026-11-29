# v2 stub: capture intelligence for contracting firms

Status: design stub, not started. v1 answers "who won what" and "what ends
soon." v2 targets firms looking for work. Their questions are: can we bid,
when, against whom, and through which contract vehicle?

Two layers, in order. Layer A uses data we already download. Layer B adds a new
source.

---

## Layer A: capture fields from the bulk downloads we already make

### Why

`EndDateSync` already reads every row of USAspending's bulk contract CSV and
keeps two columns: the potential end date and the parent company
(`app/services/end_date_sync.rb:74-77`). The same rows carry the fields a
business-development team filters on first.

### Columns (confirmed in `spec/fixtures/files/usaspending/bulk_contracts_sample.zip`)

| CSV column | New `awards` column | Why it matters |
|---|---|---|
| `type_of_set_aside_code`, `type_of_set_aside` | `set_aside_code`, `set_aside` | Who is allowed to bid (small business, 8(a), SDVOSB, WOSB, HUBZone) |
| `number_of_offers_received` | `offers_received` (integer) | 1 offer means an entrenched incumbent; 5+ means an open field |
| `extent_competed_code`, `extent_competed` | `extent_competed_code`, `extent_competed` | Full and open, competed after exclusion (a set-aside), or not competed |
| `parent_award_id_piid` | `parent_idv_piid` | The vehicle the order sits under (e.g. GSA Alliant 2); you must hold the vehicle to bid |
| `type_of_contract_pricing` | `pricing_type` | Fixed price vs. time and materials changes the bid strategy |
| `awarding_office_name` | `awarding_office` | Which contracting office buys this kind of work |
| `contracting_officers_determination_of_business_size` | `incumbent_small_business` (boolean) | Whether the incumbent counts as small |
| `solicitation_identifier` | `solicitation_number` | The join key to SAM.gov in Layer B |

Fill rates in the 25-row sample are uneven, so the tools have to say "unknown,"
not "none":

- Pricing, extent competed, and business size: 25 of 25 filled.
- Parent IDV: 21 of 25.
- Offers received: 17 of 25.
- Set-aside: 9 of 25. On task orders the set-aside is often recorded on the
  parent IDV, not the order.
- Solicitation number: 6 of 25.

Measure these on a full production window before promising any filter.

### Changes

1. **Migration:** add the columns above to `awards`, plus indexes on
   `set_aside_code`, `parent_idv_piid`, and `offers_received`.
2. **`EndDateSync`:** read the extra columns in the same row loop and write them
   in the same `UPDATE ... FROM (VALUES ...)` batch. No new download. Rename the
   class to `AwardDetailSync` if the name stops fitting; `details_checked_at`
   already marks rows as covered.
3. **Re-sync:** run a full-window detail sync on Heroku once
   (`heroku run:detached`), because existing rows have none of the new fields.
4. **Query objects:** `AwardSearch` and `ExpiringContracts` gain `set_aside`
   (a code, or a group such as `small_business` covering all small set-aside
   codes), `max_offers`, and `vehicle` (a parent IDV PIID prefix).
5. **Tools:** `search_awards` and `expiring_contracts` gain those inputs and
   return the new fields per award. `company_profile` adds a vehicles summary
   (which IDVs the company's orders sit under) and its share of set-aside work.
   Update the descriptions with "unknown means not reported" and the task-order
   caveat.
6. **Specs:** a new `bulk_contracts_sample.zip` row mapping spec, query specs for
   each filter, and request specs for the new inputs.
7. **Release:** version 0.2.0, then `server.json`, deploy, and a registry
   republish.

### Example questions it unlocks

- "VA IT contracts ending in the next 9 months that were small-business set-asides
  and got 2 or fewer offers last time."
- "Which vehicles do DHS's custom-software task orders run through?"
- "Which small businesses win the most 8(a) IT work at HHS?"

### Open questions

- Set-aside for task orders: should we inherit it from the parent IDV, if the
  parent row is in our data? Our NAICS filter may exclude the parent IDV row.
- Is the set-aside code list stable enough to group, or do we pass codes through
  as-is?

### Bonus found while stubbing: subawards come in the same zip

The bulk download already includes `Contracts_Subawards_*.csv` next to the prime
file. Risk 12 in `status.md` assumed subawards would need a second sync. They
may not. Check its columns before planning that work.

---

## Layer B: open opportunities from SAM.gov

### Why

Awards are the past. SAM.gov Contract Opportunities is the present: sources
sought, presolicitations, solicitations, and award notices. Linking an open
notice to the expiring contract it likely replaces is the feature no free tool
offers: "this RFI looks like the follow-on to X; the incumbent is Y, and it got 1
offer last time."

### API facts (from open.gsa.gov/api/get-opportunities-public-api, read 2026-11-28)

- **Endpoint:** `GET https://api.sam.gov/opportunities/v2/search`.
- **Required parameters:** `api_key`, plus `postedFrom` and `postedTo`
  (MM/dd/yyyy, at most 1 year apart).
- **Paging:** `limit` (max 1000) and `offset`. The response has
  `totalRecords` and an `opportunitiesData` array.
- **Filters:** `ncode` (NAICS), `ptype` (notice type: `p` presolicitation,
  `r` sources sought, `o` solicitation, `k` combined, `a` award, `s` special),
  `solnum`, `typeOfSetAside`, `organizationName`, `state`, `rdlfrom` and `rdlto`
  (response deadline).
- **Fields:** `noticeId`, `title`, `solicitationNumber` (may carry leading and
  trailing spaces; strip it), `type`, `baseType`, `postedDate`,
  `responseDeadLine`, `naicsCode`, `setAsideCode`, `setAside`,
  `fullParentPathName`, `active`, `uiLink`, `description` (a URL that needs
  the API key, so don't pass it to clients), `pointOfContact`,
  `placeOfPerformance`.
- **Coverage:** the API returns only the latest active version of each notice.
  History lives in SAM.gov's bulk data extracts.
- **Not stated on the page:** the daily rate limits ("limited based on the
  federal or non-federal or general roles") and the key expiration. CLAUDE.md
  says keys expire every 90 days. Confirm both from the SAM.gov account page
  before building. A low daily cap for non-federal keys would decide the
  design.

### Design

- **Table `opportunities`:** `notice_id` (unique upsert key),
  `solicitation_number` (normalized: stripped and upcased), `title`,
  `notice_type`, `base_type`, `posted_at`, `response_deadline`, `naics_code`,
  `set_aside_code`, `agency_path`, `ui_link`, `active`, `raw` (jsonb).
- **Client:** `Sam::Client` (Faraday, same retry policy as
  `Usaspending::Client`, key from `SAM_API_KEY`).
- **Sync:** `OpportunitySync` pulls the last 7 days for the same NAICS set, at
  1000 per page, as a daily Scheduler step after `sync:incremental`. Backfill
  365 days once. A few requests a day at most, which matters if the cap is low.
- **Key expiry:** `/health/data` reports the opportunity sync separately. A
  failed auth run marks it `failed` with "SAM_API_KEY rejected (expired?)". The
  award tools keep working, and the opportunity tool's response says the data is
  stale.
- **Linking to awards, in order of confidence:**
  1. Exact match between `solicitation_number` and `awards.solicitation_number`
     (from Layer A). Strong but rare: 6 of 25 sample awards had one.
  2. Same agency, same NAICS, and a response deadline within about 6 months of
     an incumbent award's `potential_end_date`. Return these as candidates
     with the reason. Never present them as certain.
  3. Title trigram similarity to the award description, used as a tiebreaker only.
- **New tool `open_opportunities`:** inputs are `agency`, `naics_code`,
  `set_aside`, `notice_type`, `due_within_days`, and `limit`. It returns notices
  with deadline, set-aside, SAM link, and `likely_incumbent` candidates, each
  with a match reason. `expiring_contracts` gains a `related_opportunities`
  field for the same links.

### Example questions it unlocks

- "Open sources-sought notices for custom software at VA due in the next 30 days."
- "For DHS contracts ending next year, is there a presolicitation out yet, and who's the incumbent?"
- "Small-business set-aside solicitations under 541511 posted this week."

### Bear case

- **Commercial tools already do this:** GovWin, HigherGov, and Bloomberg
  Government. The edge here is free plus plain English inside Claude.
- **Ongoing maintenance:** the key must be rotated by hand (on a 90-day expiry,
  if that's right), and the sync breaks quietly if no one watches
  `/health/data`.
- **Linking is the value, and it's fuzzy.** Wrong incumbent guesses cost trust
  quickly. Show match reasons, and be willing to ship without linking.
- **Scope:** CLAUDE.md lists SAM.gov as a v1 non-goal. This is a v2 milestone,
  not a patch.

---

## Suggested order

1. Layer A (about a day): migration, sync extension, filters, re-sync, 0.2.0.
2. Measure fill rates in production. Write them into the tool descriptions.
3. Get a SAM.gov key and confirm its rate limit and expiry. Go or no-go for Layer B.
4. Layer B without linking (opportunities table, sync, `open_opportunities`), 0.3.0.
5. Linking, starting with exact solicitation-number matches, 0.3.x.
