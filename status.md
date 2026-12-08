# Status

_Last updated: 2026-12-08_

## Current milestone

All 12 milestones done; v0.3.0 live at https://fedcontracts.adamfreemer.com/mcp, syncs running daily. Post-launch: traffic analytics + `/admin` dashboard (2026-12-08, not yet deployed).

## Milestones

| # | Milestone | Status |
|---|-----------|--------|
| 0 | Repo, docs, `/onboard`, Claude tooling | done |
| 1 | `rails new`, Postgres, RSpec, gems, `/up` | done |
| 2 | Migrations + models | done |
| 3 | `Usaspending::Client`, cassette, `AwardMapper` | done |
| 4 | `AwardSync` + rake tasks, 30-day local backfill | done |
| 5 | Query objects + specs | done |
| 6 | MCP endpoint + `search_awards`, verified in Inspector + Claude | done |
| 7 | Remaining three tools | done |
| 8 | rack-attack, input clamping, error handling | done |
| 9 | Landing page | done |
| 10 | Heroku deploy, backfill, scheduler, prod smoke test | done (Scheduler job + uptime monitor: Adam, dashboard) |
| 11 | README, diagram, example prompts, screenshots | done |
| 12 | Publish to MCP registry | done (`com.adamfreemer/fedcontracts` 0.1.0) |

## Next step

- Ops set up 2026-11-28: Heroku Scheduler `bundle exec rake sync:incremental` daily 10:00 UTC (Basic; first run 2026-11-29), and an UptimeRobot HTTP monitor on `https://fedcontracts.adamfreemer.com/health/data` every 5 min, email alerts (it returns 503 when the last sync is over 36 h old).
- After the first scheduled run: confirm a `scheduler.*` dyno in the logs and a new succeeded award + end-date run on `/health/data`.
- Optional: retake the landing-page screenshots with production numbers.
- Registry updates: bump `version` in `server.json` (keep in sync with `Fedcontracts::VERSION`), then `mcp-publisher login dns --domain adamfreemer.com` (key in `~/.config/mcp-publisher/`, not in the repo) and `mcp-publisher publish`.
- Portfolio section on adamfreemer.com (separate repo, Vercel) linking to the server and repo.
- v2 capture layers: Layer A done (v0.2.x). **Layer B in progress** — see [`docs/v2-capture.md`](docs/v2-capture.md) and the Layer B block below.

### Layer B progress (SAM.gov opportunities)

Step 0 probe (2026-11-29, against production awards + today's SAM bulk file):

- SAM Contract Opportunities bulk CSV: 71k active notices, **3,199 in our IT NAICS**. Streams in ~16s (download + parse + upsert), **peak RSS 27 MB** on the 223 MB file. Runtime decided: **scheduler one-off, no dyno upgrade, no Lambda** (constant-memory stream; the file won't outgrow it).
- **Exact `Sol#` matching is not the product.** 66% of IT notices match an award's `solicitation_number`, but **97.3% of matches are the single GSA MAS vehicle** (`47QSMD20R0001`); Sources Sought match 0% by nature (a recompete carries a new number). Keep exact match only as a de-noised enrichment footnote.
- **The product is the fuzzy follow-on link.** Agency join is **exact via CGAC → `agencies.toptier_code`** (civilian + DoD 097 all align), leaving only the date window fuzzy. 477 early-signal notices (Sources Sought / Presol / Solicitation), **275 (58%) land on an agency+NAICS with a contract ending ≤18mo** — real incumbent candidates. Validated end-to-end in SQL (VA→Executive Information Systems, DHS→Guidehouse, etc.).
- Caveat baked into Step 2 design: incumbents are **candidates with reasons, never certain** (a VA 541512 notice surfaced Draeger, a medical-device firm); favor Sources Sought / Presol / Solicitation and handle GSA MAS specially (it's vehicle noise, not a follow-on).

Step 1 (foundation): `opportunities` table + migration, `Opportunity` model, `Sam::BulkDownload` (streams the public CSV, pins the 47-col header, fails loudly on drift), `OpportunitySync` (NAICS filter, upsert on `notice_id`, own `sync_runs` kind — independent of the award pipeline so a failure never staled award data), `sync:opportunities` rake task.

Step 2 (the product — done, not yet deployed):

- `open_opportunities` MCP tool (5th tool) + `OpenOpportunities` query. Inputs agency (department-level via CGAC), naics_code, set_aside (+small_business group), notice_type, due_within_days, include_inactive, limit/offset. Returns notices each with up to 3 `likely_incumbents`.
- Follow-on linking (fuzzy, by design): same agency (CGAC → `toptier_code`) + NAICS + incumbent ending ≤18mo, ranked by pg_trgm title↔description similarity. Confidence bands are honest about pool size: `sole_incumbent` / `shortlist_of_N` for small pools (≤5); `strong_title_match` / `possible_title_match` for large ones; **no candidate at all** when a large pool has no real title match (VA 541519 = 1,071 contracts, so a raw "one of 1071" would be noise). GSA MAS vehicle excluded.
- Gate on `notice_type` (lifecycle state), not `base_type`: a combined-synopsis notice later awarded reads notice_type "Award Notice" and must not count as open.
- Truncated notice `description` column added (names the incumbent often enough to disambiguate; full text via `sam_url`).
- Reverse link: `expiring_contracts` contracts now carry `related_opportunities` (`RelatedOpportunities` query, same match from the award's side).
- Specs: query + reverse-query + request specs; full suite 214 green, RuboCop clean. Caught two bugs in review: NULL-dropping `NOT IN` on solicitation_number, and award-notices leaking past the type filter.

Shipped 2026-11-29 as **0.3.0**: deployed to Heroku (v15, prod migrations ran), prod backfilled (3,199 notices), `/health/data` reports the opportunity sync, README + diagram updated, registry republished (`com.adamfreemer/fedcontracts@0.3.0`). Prod verified: 5 tools live, `open_opportunities` returning real notices with incumbent candidates. Registry `description` trimmed to 99 chars (registry caps it at 100).

Scheduler job added (Adam, 2026-11-29): daily `bundle exec rake sync:opportunities` at 10:30 UTC, alongside the 10:00 award sync. Pipeline fully autonomous.

### Post-launch QA fixes (2026-11-29, from an independent Claude eval of the live tools)

An independent Claude, using the deployed tools, wrote a findings report. Acted on the honesty-critical ones:

- **`related_opportunities` brought to parity with `open_opportunities`.** It had no similarity floor, no exposed score, and no dedup, so `expiring_contracts` attached weak, repeated notices ("same 3 Secret Service video notices on a Salesforce renewal"). Now: floor at 0.2, exposes `title_similarity` + a `confidence` band, collapses reposts of one notice (same title, different notice_id), returns empty when nothing clears the floor.
- **Confidence labels recalibrated.** "strong_title_match" fired at a 0.3 trigram, overselling. Renamed to `close_title_match` (>=0.35, where genuine matches land) / `weak_title_match` (0.2-0.35); floor raised 0.15 -> 0.2 (0.15 admitted near-random overlaps like janitorial-vs-clinical at 0.18). `sole_incumbent` / `shortlist_of_N` unchanged.
- **Docs the AI reads** (tool `description` blocks + server `instructions`, not README/page): updated to the real confidence values and a job-search pairing hint (pair with Indeed/ZipRecruiter/LinkedIn connectors — this server names companies, those find openings).

Verified not-a-bug: `option_status` discriminates in prod (12,355 final_period vs 4,193 options_remaining); the eval's "all final_period" was a window-skewed sample.

### P0 fixes from a live ChatGPT eval (2026-11-29)

ChatGPT ran 12 live tool calls. Fixed its P0s:

- **USCIS (sub-agency) failed on `open_opportunities`** and the error told you to try USCIS. Now a sub-agency resolves to its parent department via the awards that carry both, then narrows on SAM's `sub_tier` (spelled "US CITIZENSHIP AND IMMIGRATION SERVICES"; both sides compared as letters/digits only). Response notes that department-wide offices (DHS OPO) post some component work.
- **Duplicates in the listing.** Notices collapse per procurement (agency + sub-tier + case-folded title) to the newest, with `notice_count`. In prod, 2,676 rows were extra copies (most of them the excluded GSA MAS).
- **"Active" was not "answerable."** 2,845 of 3,199 active notices were past their response deadline. Default now lists only `status` open / no_deadline; `include_closed` shows `response_closed`. `text_flags` keyword-flags `sole_source_intent` and `superseded_or_cancelled` (flag, never filter). Same deadline rule on `related_opportunities`.
- **Scarcity was posing as confidence.** `sole_incumbent` / `shortlist_of_N` removed. Confidence now describes evidence about the award: `piid_in_notice` > `named_in_notice` > `close_title_match` > `weak_title_match` > `agency_naics_only` (small pools only); pool size is a separate `candidate_pool_size`. Output key renamed `likely_incumbents` -> `incumbent_candidates`. Name matching is whole-word: a first cut matched "ANALYTICA LLC" inside "analytical", caught on real data and covered by a spec.
- **Lapsed current periods.** `expiring_contracts` adds `current_period_ended` when `end_date` is past but a potential end is in the window.
- Tool description now says notice text is untrusted source data (prompt-injection hygiene).

Benchmark against a commercial GovCon intelligence product (2026-11-29), round 1: two runs of the same ten questions, with expected answers visible, so treat as preliminary. Roughly even on the core federal IT questions; the commercial product wins on breadth (subawards, labor rates, named vehicles). Where the two disagreed on dollar figures, FedContracts matched the USAspending API in all four checked (36C10B22C0025 $40.16M, 70SBUR26F00000002 $56.26M, 36C24726F0325 $0.55M, 36C10B27C0005 $8.91M).

Fixes from those runs: `open_opportunities` takes `keyword` (all words in title or text); `current_period_ended` is on every award; when a notice names its awardee, or flags sole-source intent, weak title matches and agency/NAICS-only candidates are dropped beside it (the SNOMED notice listed two unrelated companies next to the named awardee).

Round 2 (answer key built from USAspending and SAM.gov, random sample, two isolated chats): the commercial product won clearly. FedContracts' lookups: 13 correct, 0 wrong, 23 missing. It held all four A1-A4 contracts with the key's exact values but could not reach them: `search_awards` keyword matched descriptions only. Answer-key errors: A3's PIID is shared by several awards; B2's incumbent was findable (36C10B25F0043, Transformation Support Services 2.0). Fixed after round 2 (v21): PIID lookup in `search_awards` (case and dashes ignored, days window bypassed, shared PIIDs return every match, `matched_by` field, UPPER(piid) index); notices return `solicitation_number` and `keyword` matches it. Round 3 (fresh seed, run 2026-11-29): FedContracts 40/40 on contract lookups, 0/12 on notices; the commercial product won the analysis questions. Root cause of the notice misses: SAM codes Navy, Army and Air Force notices under their own CGAC (017, 021, 057), so 344 of 467 DoD notices were invisible to agency filters and incumbent matching. Fixed: those CGACs fold into 097 at sync (original kept in raw), and sub-tier matching treats DEPT as DEPARTMENT. ChatGPT also rejected `keyword` from a stale cached tool list even after a reconnect; production does advertise it.

Not fixed: 14 notices carry "Â" mojibake from mixed UTF-8 fragments inside SAM's otherwise cp1252 file (upstream; P3).

Market check (2026-11-29): established commercial GovCon intelligence products already ship MCP servers with far broader data, so MCP access alone is not a differentiator.

Deliberately not done: a `company_jobs` tool (the job-connector ecosystem — official LinkedIn, Indeed, ZipRecruiter, dozens of community ones — already covers it; out of this server's lane) and a DoD announcements source (SAM already covers DoD opportunities; war.gov RSS is weak/fragile). Deferred post-Monday: services-as-default `work_type`, a compact output mode, signing-date-vs-obligation trend in `company_profile`.

### Traffic analytics (2026-12-08)

A LinkedIn post drove ~370 `POST /mcp` from 88 IPs in 8 hours (router logs only; Heroku keeps 1,500 lines and Basic dynos have no Metrics). Built first-party logging:

- `RequestLogger` Rack middleware (after RemoteIp, before Rack::Attack) writes one `request_logs` row per request: path, status, ms, IP, UA, referer; for `/mcp` also JSON-RPC method, tool name + arguments, `isError`, the tool's one-line summary, and client name/version from `initialize` (copied onto later calls from the same IP + UA, since the transport is stateless). Skips `/up`, `/health/data`, `/admin`. Never fails a request.
- `/admin`: HTTP Basic (`ADMIN_USER` / `ADMIN_PASSWORD`; 404 when unset), throttled 10/min/IP, `noindex`. `TrafficReport` query: totals, daily chart, per-tool calls/errors/latency, clients, top argument values, recent calls, IPs, UAs, referrers, 404 probes.
- First day of data (2026-12-08): 724 MCP requests, 3 tool calls, 2 of them probes. The traffic is MCP directories, liveness monitors and research scanners (mcpbeat, glama, HostedMCPBot, census bots), not people. Added a `bot` flag (self-identified UA / clientInfo, or `__probe__` tool names; generic `node`/`python-httpx` deliberately not flagged since mcp-remote sends `node`), a people/bots/all toggle (people by default), and hourly charts for 24h with tool calls on their own scale. Decided not to block bots: the directories drive discovery, liveness checks drive listing status, and they cost almost nothing.
- Retention 180 days via `rake analytics:prune`. Deploy steps: set `ADMIN_USER`/`ADMIN_PASSWORD`, add a daily Scheduler job for `bundle exec rake analytics:prune`.

## Blockers

None.

## Open questions / risks

1. **`expiring_contracts` coverage gap — mitigated at M7.** The award search can't filter on period-of-performance end. DID(IT) II proved the gap: its last action was 2025-11-20, one week outside a 365-day window, and it ends 2026-10-15. Backfill is now 730 days, since a contract in its final option year can go 12–18 months without an action. Contracts quiet for 2+ years are still missed; the tool description says so.
2. **Recipient upsert key can be null.** Resolved in schema: non-null unique `recipient_key` (USAspending ID, else normalized name). The mapper (M3) owns the normalization.
3. **Agency key — resolved at M3.** `Awarding Agency Code` is the toptier code (e.g. `070` = DHS). The API does not return abbreviations, so "DHS"-style matching needs `/api/v2/references/toptier_agencies/` in the sync (M4).
4. **`mcp` gem — resolved at M6.** 1.11's `StreamableHTTPTransport` supports `stateless: true` + `enable_json_response: true`; mounted directly as a Rack app. Argument validation against the input schema is built in (tool-level `isError`); unexpected exceptions become a generic JSON-RPC error with no message (CWE-209), reported via `exception_reporter`.
5. **Heroku Ruby version — resolved at M10.** `ruby file: ".ruby-version"` in the Gemfile; the buildpack uses 3.3.14.
6. **Descriptions are truncated to 250 chars** by the search API. Keyword search only sees that prefix. Acceptable for v1; mention it in the `search_awards` description.
7. **Paging cap — handled at M4.** Page-based paging fails with 422 past 50,000 results. The sync uses 30-day windows with `date_type: "action_date"`, which partition exactly (12 monthly counts summed to the 365-day total of 53,914; largest window ~7.7k).
8. **DoD has no recent data.** The 30-day local backfill had 0 DoD awards (90-day publication delay). Demo prompts should use civilian agencies (DHS, HHS, VA, Treasury), and tool descriptions must state the DoD delay.
9. **"Recent" vs. stored.** Of 3,297 awards with activity in the last 30 days, only 570 were signed in that window; the rest are older contracts with recent modifications (signed as far back as 2001). `recent_awards` must filter on `action_date` (signed), not just "is in the DB".
10. **Company acronyms aren't matched.** `company_profile(name: "GDIT")` finds nothing; the recipient is "GENERAL DYNAMICS INFORMATION TECHNOLOGY". Fine for v1; tool description should ask for the company's legal name.
11. **Current vs. potential end date — resolved.** A sample of 40 contracts "expiring in 180 days" had 19 with option years remaining. `EndDateSync` fills `potential_end_date` for every award from USAspending bulk downloads (one per 30-day window; daily run = 1 download). `expiring_contracts` labels each result `final_period` / `options_remaining` / `unknown` and supports `recompete_only`. After the 2-year fill: 102 of 102,020 awards unchecked; of 16,511 ending in 180 days, 12,335 final period, 4,174 options remaining, 2 unknown. USAspending's download service occasionally fails to generate a file ("An error occurred."); each window is retried once, then skipped and reported, without aborting the run.
12. **Subawards (v2 candidate, strong).** Spec lists subawards as a v1 non-goal. DGIB shows why they matter for this audience: 47% of obligations ($233M) went to 20+ small subs, and that's where many engineers are employed. Small firms looking for primes to team with are a likely user group too. Bear case: subaward data is self-reported by primes, first tier only, late and patchy, and it needs a second sync, table, and tool. `spending_by_award` supports `subawards: true` mode, so the client mostly carries over. Don't start before v1 ships.
13. **USAspending blocks bursts — monitoring added at M8.** On 2026-11-27 a 4-thread enrichment run (~10 req/s, right after a 100k-record backfill) got our IP connection-reset on every endpoint (curl too). Never parallelize calls to USAspending; both syncs are sequential, and end dates now come from a handful of bulk downloads instead of per-award calls. If production gets blocked, the daily incremental sync fails and data_freshness goes stale until it lifts. Tool calls are unaffected (Postgres only). M8: `/health/data` returns 503 when the last successful award sync is over 36h old (point an external uptime monitor at it in M10); dropped connections raise `Usaspending::Client::ConnectionRefused` and runs are flagged `rate_limited`; tool responses carry `data_freshness.stale`.

## Decisions log

- 2026-11-27: Rails app lives at the repo root (not a `fedcontracts/` subdirectory).
- 2026-11-27: One public repo, `fedcontracts-mcp` (default branch `master`). Registry name `io.github.adamfreemer/fedcontracts`. Positioning: curated hiring/recompete signals, not full USAspending coverage (that space is crowded).
- 2026-11-27: Planned `rails new . --api -d postgresql --skip-solid --skip-kamal --skip-test` (Heroku, single DB, RSpec).
- 2026-11-27: Claude tooling at project scope: `mcp-server-dev` and `playwright` plugins, Heroku MCP (`heroku mcp:start`) in `.mcp.json`. Use `gh` CLI instead of the GitHub MCP. No extra design plugins (`frontend-design` is enabled at user level).
- 2026-11-27: Heroku: Basic dyno or higher (Eco sleeps); Essential-0 Postgres should be enough.
- 2026-11-27: Rails 8.1 rather than pinning 8.0. (`rails new` used 8.1.3; the lockfile resolved to 8.1.4.1 under `~> 8.1.3`.)
- 2026-11-27: Ruby 3.3.14. Brakeman flagged a critical RCE in 3.3.6 (CVE-2026-132825). Built with RVM against Homebrew `openssl@3`: the default build mixed OpenSSL 1.1 libs with newer headers and failed.
- 2026-11-27: Kept the generated Rails CI (brakeman, bundler-audit, rubocop) and added an RSpec job. Kept the generated Dockerfile (unused on Heroku buildpacks).
- 2026-11-27: M1 pushed; CI green on all three jobs (scan_ruby, lint, test).
- 2026-11-27: M2 schema: `awards.recipient_id` and `awarding_agency_id` are NOT NULL FKs; `raw` jsonb defaults to `{}`; `sync_runs.status` is a string enum (running/succeeded/failed); `SyncRun.data_freshness` = latest successful `finished_at`. Trigram index on `awards.description` only, per spec; fuzzy name indexes (recipients, agencies) deferred to M5 when the queries exist.
- 2026-11-27: M3 `Award.action_date` = USAspending `Base Obligation Date` (date signed). The search API doesn't expose the latest transaction date, and the signed date is the better "who just won work" signal for `recent_awards`. The raw record keeps `Last Modified Date`.
- 2026-11-27: M3 sync request omits `date_type`, so the API default applies: latest action on/after the window start, signed on/before its end. Sort is `Base Obligation Date` desc (stable, unlike `Last Modified Date`).
- 2026-11-27: M3 retries on 429/5xx/timeouts (4 retries, exponential backoff with jitter); 4xx like 422 fail fast. Cassettes strip `Set-Cookie`.
- 2026-11-27: M4 sync uses `date_type: "action_date"` (not the API default). Same set of contracts over the full range, but adjacent windows don't overlap: the default would fetch ~240k records to get 54k.
- 2026-11-27: M4 agency abbreviations come from `/api/v2/references/toptier_agencies/`, fetched once per run. National Gallery of Art and Smithsonian have none upstream.
- 2026-11-27: M4 30-day local backfill: 3,297 awards (matches the API count exactly), 1,066 recipients, 54 agencies, 0 skipped, ~29s. Re-running is idempotent.
- 2026-11-27: M5 agency matching: toptier abbreviation, or sub-agency acronym derived from its name (USCIS, FEMA, CBP; aliases for CMS and CDC); only if no acronym matches, a 4+ character name fragment. Prevents "ICE" matching "Justice".
- 2026-11-27: M5 company matching groups recipient rows by normalized name (Leidos has 5 UEIs under one name). Exact UEI > exact name > substring > trigram. Trigram-only matches are always returned as candidates, never as a profile ("Excella" must not silently become "Excelous").
- 2026-11-27: M5 `recent_awards` and `search_awards` window on `action_date` (signed). `expiring_contracts` on `end_date`. Company trend = last 8 calendar quarters by signed date, zero-filled.
- 2026-11-27: Added `examples.md`: DID(IT) II (Excella/USCIS, ended 2026-10-15) and GIBCT (contract TBD) as reference cases for specs and demos.
- 2026-11-27: GIBCT confirmed as part of Accenture Federal's DGIB contract `36C10D21N0007` (VA/VBA). `examples.md` §2 updated with subaward data. Exposed risks 11 (current vs. potential end date) and 12 (subawards).
- 2026-11-27: M6 `/mcp` = official transport mounted in routes, stateless JSON, `serve_subscriptions_listen: false`. Fresh server + transport per request (cheap; reload-safe). Host-header protection on: loopback by default, deployed hosts via `MCP_ALLOWED_HOSTS` (must be set on Heroku at M10).
- 2026-11-27: M6 tool responses: `structuredContent` plus two text blocks (one-line summary, same JSON). The gem doesn't text-serialize Hash structured content, and some clients only read text. Every payload has `data_freshness`. Awards expose `signed_date` (= `action_date`) to avoid the ambiguous name.
- 2026-11-27: M6 input schemas are closed (`additionalProperties: false`) with explicit bounds, so bad input is a readable tool error. Unmatched agency is a tool error with guidance; no matches is an empty success.
- 2026-11-27: M6 verified with curl, MCP Inspector CLI, and a headless Claude Code session (`claude -p --mcp-config`): asked about DHS software/cloud awards without naming the tool, Claude called `search_awards(agency: DHS, days: 30, limit: 100)` and separated license resales from staffing signals.
- 2026-11-27: M7 (Adam's call) fetch the real end date rather than caveat-only, after the 19/40 sample. Backfill window raised to 730 days because DID(IT) II fell just outside 365.
- 2026-11-27: M7 `expiring_contracts` matches on current end OR potential end in the window, ordered by the event date (current end if still ahead, else potential end). DGIB-style contracts (current period lapsed, options running) appear when their potential end nears.
- 2026-11-27: M7 tool descriptions point at each other ("for X prefer Y"), state the 2-year window, the DoD lag, prime-only scope, and how to read resale vs. services awards. `company_profile` returns `ambiguous` with candidates as a normal result (not an error) and tells the client to ask the user.
- 2026-11-27: 365-day backfill: 53,897 awards + 17 skipped (Treasury bureau orders with no agency code upstream) = API count 53,914. ~8 min.
- 2026-11-27: M7 EndDateEnricher first used 4 threads; that produced SSL EOF errors and then an IP block from USAspending. Rewritten as sequential, rate-limited (0.4s between requests), prioritized (soonest end first), capped (5,000/run), with a circuit breaker (10 consecutive failures). Simpler code too: no threads, no interlock workaround.
- 2026-11-27: 730-day backfill: 102,020 awards + 17 skipped (Treasury bureau orders without an agency code). ~16 min.
- 2026-11-27: M7 result limit max lowered 100 -> 50 (spec said 100). A 100-contract `expiring_contracts` response was 76k chars, over Claude Code's tool-output limit; 50 is ~38k. Dropped `naics_description` from award lists.
- 2026-11-27: M7 `expiring_contracts` reports `unchecked_count` and says so in the summary, so an empty `recompete_only` result isn't mistaken for "no recompetes" while enrichment is incomplete.
- 2026-11-27: M7 headless Claude checks with `examples.md` prompts (DID(IT), DGIB, VA recent + expiring) used all four tools sensibly. Found an unconfirmed DID(IT) -> ODOS 3.1 link and a DGIB follow-on order ending 2026-12-29. Exposed the payload-size bug and the signing-date window trap in `search_awards` (description now says to widen `days`).
- 2026-11-27: Pipeline visibility (Adam's call): public status panel on the M9 landing page plus an external uptime alert on `/health/data`. No admin portal (would need auth, mostly duplicates `heroku logs`/console; buttons can't run multi-minute jobs inside Heroku's 30s request limit). Read-only admin behind Basic auth remains an easy v1.1 add-on.
- 2026-11-27: M8 `sync_runs.kind` (`awards` | `end_dates`) + `details` jsonb. EndDateEnricher records its own run (checked/failed/remaining/stopped_early); `sync:*` tasks exit non-zero if enrichment stopped early. `data_freshness` only counts award runs.
- 2026-11-27: M8 `/health/data` is public, so it summarizes failures (status, counts, `rate_limited`) and never echoes error text. 30 req/min/IP.
- 2026-11-27: M8 rack-attack: `/mcp` 60 req/min/IP (`MCP_RATE_LIMIT_PER_MINUTE`), JSON-RPC-shaped 429 with Retry-After. In-memory store: per process, so limits multiply with dynos/Puma workers. Disabled in specs except `rate_limit_spec`.
- 2026-11-27: M8 optional `MCP_BEARER_TOKEN` (constant-time compare, 401 + WWW-Authenticate). Transport `max_request_bytes` 64 KiB. String inputs have `maxLength` (keyword/name 200, agency 100).
- 2026-11-27: Potential end dates now come from USAspending bulk downloads (Adam's call), replacing per-award lookups: one async download per 30-day window (25 for the backfill, 1 daily, ~70–90s each to generate). `EndDateSync` also fills `recipients.parent_name` (spec field, previously always empty). Option status no longer limited to awards >= $100k.
- 2026-11-27: Not re-architecting the award sync onto bulk downloads for v1. Checked first: CSV descriptions are identical to the search API's (my M3 "truncated at 250" was from a 10-row sample; ~1.5% of descriptions are exactly 250, max is 2,200). The CSV has no USAspending recipient ID (would force re-keying recipients by UEI). Its extra fields (latest action date, total value with options, set-aside/small-business flags, parent award) would be new tool features. Candidate for v1.1.
- 2026-11-27: M9 built by a background agent in an isolated worktree (separate test DB, port 3002), reviewed and fast-forward merged. `PagesController < ActionController::Base` + ERB + inline CSS, no JS framework or external assets. Tool summaries render from `McpEndpoint::TOOLS`; status panel from `DataHealth#report` / `#recent_runs` (no error text). `/` throttled 60/min/IP.
- 2026-11-27: `EndDateSync` retries a failed window download once, then continues and marks the run failed with `details.failed_windows` (the 2-year fill hit one "An error occurred." from USAspending and aborted before this). Dropped connections still stop the run at once.
- 2026-11-28: M10 deploy. Heroku app `fedcontracts` (us), Basic web dyno (Heroku defaulted to Eco, which sleeps), Essential-0 Postgres, Scheduler add-on. Custom domain `fedcontracts.adamfreemer.com`: CNAME in Vercel DNS (adamfreemer.com's nameservers) to the herokudns target, ACM (Let's Encrypt) certificate. DNS only, no traffic through Vercel. `config.hosts` and the MCP transport share `MCP_ALLOWED_HOSTS` (both hostnames); `/up` exempt.
- 2026-11-28: Production backfill in a detached one-off dyno (`heroku run:detached`): awards 14 min (101,925 upserted, 17 skipped), bulk end dates 40 min (101,921 updated, 8,415 parents, 0 failed windows, 4 unchecked). No throttling from USAspending on Heroku's IP. Headless Claude run against prod passed (VA recompetes + Accenture Federal profile).
- 2026-11-28: DID(IT) removed from public-facing examples (landing page prompts, search_awards description). Still in README.md and examples.md pending Adam's call.
- 2026-11-28: M11 done. Claude.ai custom connector verified against prod: Plugins, Add, Custom connector; it auto-detects "No sign-in" and lists the tools as read-only (from our annotations). The connector icon falls back to adamfreemer.com's favicon. Claude.ai calls come from many Anthropic IPs (160.79.106.x), so the per-IP throttle doesn't lump all Claude.ai users into one bucket. README screenshot taken in an incognito chat so Claude.ai memory doesn't leak personal context.
- 2026-11-28: M12 done. Published `com.adamfreemer/fedcontracts` 0.1.0 to registry.modelcontextprotocol.io (remote, streamable-http). Ownership by DNS: TXT `v=MCPv1; k=ed25519; p=...` on adamfreemer.com (Vercel DNS); the Ed25519 private key lives in `~/.config/mcp-publisher/adamfreemer-ed25519.pem` (0600), outside the repo. Losing it means generating a new key and replacing the TXT record.
- 2026-11-28: Keyword search can't find tech stacks. Over 730 days: "Ruby" 0, "Rails" 5 (all false hits: GuardRails, cart rails, Dell VxRail), "digital services" 20, "software development" 90, "modernization" 393, vs. NAICS 541511 (custom programming) >= $1M: 1,356. Claude.ai found the right Rails shops (Oddball, Ad Hoc, Agile Six, Steampunk) by going through company names. v2 idea: a work-type / "digital services firms" view so clients don't rely on description keywords.
- 2026-11-28: v0.1.1. `naics_code` matches as a prefix (the schema allowed 2-6 digits but the query was exact, so "5415" returned nothing). VA files much development under 541512: VA + 541511 >= $1M over 180 days = 15, 541512 = 23, prefix 54151 = 151. `search_awards` gets `offset` / `next_offset` (a 54-award DHS query dropped 4 at the 50 cap); the other tools stay capped. Republished to the registry as 0.1.1.
- 2026-11-28: v0.2.0 Layer A (`docs/v2-capture.md`). `EndDateSync` (name kept: `sync_runs.kind = "end_dates"`, the rake task, and the landing page label all use it) now also fills `set_aside_code`, `set_aside`, `offers_received`, `extent_competed_code`, `extent_competed`, `parent_idv_piid`, `pricing_type`, `awarding_office`, `incumbent_small_business`, `solicitation_number` in the same batched UPDATE. Filters live in `CaptureFilter`, shared by `AwardSearch` and `ExpiringContracts`: `set_aside` (code, or `small_business` = SBA SBP RSB ESB VSB 8A 8AN HZC HZS SDVOSBC SDVOSBS WOSB WOSBSS EDWOSB EDWOSBSS VSA VSS ISBEE), `max_offers` (NULL excluded), `vehicle` (parent IDV PIID prefix). `company_profile` adds `top_vehicles` and `set_aside_share` (small-business share of awards with a reported set-aside). Local 30-day detail sync, 2,816 awards: pricing, extent competed, office, business size 100%; parent IDV 86.4%; offers 79.4%; solicitation number 49.1%; set-aside 46.1% (SBA 569, NONE 355, SDVOSBC 114, 8AN 97, WOSB 52, HZC 45, 8A 38, SDVOSBS 15, WOSBSS 5, ISBEE 3, SBP 2, EDWOSBSS 2, EDWOSB 1; every non-NONE code is in the small-business group). Orders with a parent IDV: 916 of 2,434 carry a set-aside. Production needs a full-window detail sync before the filters cover older awards.
- 2026-11-28: Layer B (SAM.gov opportunities) goes ahead on the public bulk extract, not the API. A no-role non-federal personal key gets 10 requests a day (1,000 with a role), and keys must be rotated every 90 days; both are SAM-wide defaults, not stated on the Opportunities page. `ContractOpportunitiesFullCSV.csv` on the public `falextracts` S3 bucket needs no key: 229 MB, rebuilt nightly, every active notice with full descriptions; weekly per-fiscal-year archive files hold closed notices. Its layout is undocumented, so pin a header check. Unread: the Data Services terms shown at SAM.gov login. Design in `docs/v2-capture.md`.
- 2026-11-28: v0.2.0 deployed (Heroku v12) and republished to the registry. Production detail re-sync (`sync:end_dates`, 730 days) took 35 min on a Basic one-off dyno: 101,920 awards updated, 0 failed windows. Production fill rates (101,925 awards): pricing and business size 100%, parent vehicle 86.2%, offers 71.2%, solicitation number 37.2%, set-aside 37.1%; lower than the 30-day local sample. 31,724 awards (31%) got exactly 1 offer. Live check: VA, final period within 270 days, small-business set-aside, <= 2 offers: 228 contracts.
- 2026-11-28: v0.2.1, from a Claude.ai capture run ("VA contracts ending next year, small-business set-aside, one bidder"). `expiring_contracts` always started today and couldn't page, so December 2026 filled all 50 slots and Claude split the query a dozen ways and still reported partial coverage. Added `starting_in_days` (0-730), `offset` / `next_offset`, and the window bounds in the response. Added `work_type` (services / products by PSC first character; 100% filled) to `search_awards` and `expiring_contracts`. Claude guessed that single bids mostly reflect product resale; production says otherwise: one offer on 31% of services awards (18,917 of 61,519) vs 32% of products (12,806 of 40,403).
