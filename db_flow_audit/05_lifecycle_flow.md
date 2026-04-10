# Facebook Integration — Complete Lifecycle Flow

> End-to-end lifecycle from first connection to ongoing data sync.
> Covers every state transition, every DB write, every background job, and every failure path.

---

## Lifecycle Overview

```
┌─────────────────────────────────────────────────────────────────────┐
│                     FULL INTEGRATION LIFECYCLE                      │
│                                                                     │
│  [SETUP LIFECYCLE]          [DATA LIFECYCLE]      [TOKEN LIFECYCLE] │
│                                                                     │
│  1. OAuth Connect ──────►  4. Manual Extract ──► 7. Token Valid?   │
│       ↓                         ↓                      ↓           │
│  2. Select Page  ──────►  5. Auto Sync (2h)  ──► 8. Extend Token  │
│       ↓                         ↓                      ↓           │
│  3. Select AdAccount ──►  6. Lead Sync (9AM) ──► 9. Expire & Fail │
│                                                                     │
└─────────────────────────────────────────────────────────────────────┘
```

---

## LIFECYCLE 1 — Connection Setup (One-Time Per Org)

```
                         ┌──────────────────────────────────────────┐
                         │  STATE: No Facebook connection for org    │
                         │  DB: No rows in social/integration tables │
                         └────────────────────┬─────────────────────┘
                                              │
                              GET /auth/facebook?org_id=100
                                              │
                              ┌───────────────▼──────────────────┐
                              │  Build OAuth dialog URL          │
                              │  State = AES({ user_id, org_id })│
                              │  No DB write yet                 │
                              └───────────────┬──────────────────┘
                                              │
                              [User sees Facebook consent screen]
                              [User clicks Allow]
                                              │
                              GET /callback/facebook?code=X&state=Y
                                              │
              ┌───────────────────────────────▼──────────────────────────────┐
              │  Decrypt state → orgId=100, userId=1                         │
              │                                                               │
              │  Facebook API Call 1:                                         │
              │  GET /v21.0/oauth/access_token?code=X&client_id=...          │
              │  ← { access_token: "EAA...", expires_in: 5183944 }           │
              │                                                               │
              │  Facebook API Call 2:                                         │
              │  GET /me?fields=picture,name&access_token=EAA...             │
              │  ← { id: "10234567890", name: "Seetha", picture: {...} }     │
              │                                                               │
              │  DB WRITE 1:                                                  │
              │  SOCIAL table (INSERT or UPDATE by Account_Id)               │
              │  ┌──────────────────────────────────────────────────────┐    │
              │  │ id | account_id   | access_token | profile_name | .. │    │
              │  │ 1  | 10234567890  | EAA...       | Seetha       | .. │    │
              │  └──────────────────────────────────────────────────────┘    │
              │  (Bug: token_expiry_ms not stored here — should be)          │
              │                                                               │
              │  DB WRITE 2:                                                  │
              │  INTEGRATION table (INSERT or UPDATE)                         │
              │  ┌──────────────────────────────────────────────────────┐    │
              │  │ id | org_id | channel_id | channel_type | token_type │    │
              │  │ 1  | 100    | 1          | 12           | 1          │    │
              │  └──────────────────────────────────────────────────────┘    │
              └──────────────────────────────────────────────────────────────┘
                                              │
                         ┌────────────────────▼─────────────────────┐
                         │  STATE: Facebook user connected          │
                         │  DB: SOCIAL row (id=1, user token)       │
                         │      INTEGRATION row (token_type=1)      │
                         └────────────────────┬─────────────────────┘
                                              │
                              GET /facebook/pages/list?org_id=100
                                              │
              ┌───────────────────────────────▼──────────────────────────────┐
              │  DB READ: INTEGRATION → channel_id=1                         │
              │  DB READ: SOCIAL → access_token, account_id (fb_user_id)     │
              │                                                               │
              │  Facebook API Call:                                           │
              │  GET /{fb_user_id}/accounts                                   │
              │  ?access_token=EAA...&fields=id,name,picture,access_token    │
              │  ← [ { id: "111222333", name: "My Page", access_token:"..." }]│
              │                                                               │
              │  No DB write — just returns list to frontend                  │
              └──────────────────────────────────────────────────────────────┘
                                              │
                              [User selects a page]
                              POST /facebook/pages/store
                                              │
              ┌───────────────────────────────▼──────────────────────────────┐
              │  DB READ: INTEGRATION (token_type=1) → user access token     │
              │  FB API: GET /{fb_user_id}/accounts (re-fetch with tokens)   │
              │                                                               │
              │  DB WRITE 3:                                                  │
              │  SOCIAL table (INSERT page row or UPDATE modified_time)       │
              │  ┌─────────────────────────────────────────────────────┐     │
              │  │ id | account_id | access_token | profile_name   | . │     │
              │  │ 1  | 10234567890| EAA(user)... | Seetha         |   │     │
              │  │ 2  | 111222333  | EAA(page)... | My Page        |   │← new│
              │  └─────────────────────────────────────────────────────┘     │
              │                                                               │
              │  DB WRITE 4:                                                  │
              │  INTEGRATION table (INSERT page mapping)                      │
              │  ┌────────────────────────────────────────────────────┐      │
              │  │ id | org_id | channel_id | channel_type | token_type│      │
              │  │ 1  | 100    | 1          | 12           | 1        │      │
              │  │ 2  | 100    | 2          | 12           | 2        │←new  │
              │  └────────────────────────────────────────────────────┘      │
              │                                                               │
              │  DB WRITE 5:                                                  │
              │  JOB + REPEATED_JOB tables (daily lead sync job)             │
              │  ┌──────────────────────────────────────────────────────┐    │
              │  │ job: class=FacebookLeadSyncJob, org_id=100           │    │
              │  │ repeated_job: EVERY_DAY, starts tomorrow 9AM         │    │
              │  └──────────────────────────────────────────────────────┘    │
              └──────────────────────────────────────────────────────────────┘
                                              │
                              GET /facebook/adaccounts/list?org_id=100
                                              │
              ┌───────────────────────────────▼──────────────────────────────┐
              │  DB READ: INTEGRATION (any token_type) → user token          │
              │  FB API: GET /v19.0/{fb_user_id}/adaccounts                  │
              │  ?fields=id,account_id,name,account_status,currency,timezone │
              │  ← [ { id: "act_765...", name: "My Ad Account", ... } ]      │
              │                                                               │
              │  No DB write — just returns list to frontend                  │
              └──────────────────────────────────────────────────────────────┘
                                              │
                              [User selects an ad account]
                              POST /facebook/adaccounts/store
                                              │
              ┌───────────────────────────────▼──────────────────────────────┐
              │  DB READ: INTEGRATION (token_type=1) → user token            │
              │  DB READ: INTEGRATION (token_type=2) → page row              │
              │  FB API: GET /v19.0/{fb_user_id}/adaccounts (re-fetch)       │
              │                                                               │
              │  DB WRITE 6: (current design — wrong, see audit)             │
              │  SOCIAL: UPDATE page row to add ad_account_id                │
              │  ┌────────────────────────────────────────────────────────┐  │
              │  │ id | account_id | access_token | ad_account_id     |.. │  │
              │  │ 2  | 111222333  | EAA(page)... | act_765709165513273│  │  │
              │  └────────────────────────────────────────────────────────┘  │
              │                                                               │
              │  IMPROVED design: INSERT into facebook_ad_accounts table     │
              │  ┌──────────────────────────────────────────────────────┐    │
              │  │ id | org_id | page_id | act_id           | is_primary│    │
              │  │ 1  | 100    | 2       | act_765709165513 | true      │    │
              │  └──────────────────────────────────────────────────────┘    │
              └──────────────────────────────────────────────────────────────┘
                                              │
                         ┌────────────────────▼─────────────────────┐
                         │  STATE: Fully configured                  │
                         │  SOCIAL: 2 rows (user + page)            │
                         │  INTEGRATION: 2 rows (token_type 1 + 2)  │
                         │  SOCIAL.ad_account_id: act_765...         │
                         │  REPEATED_JOB: lead sync scheduled        │
                         └──────────────────────────────────────────┘
```

---

## LIFECYCLE 2 — Ads Data Extraction (Manual Trigger → Auto-Sync)

```
                    GET /facebook-ads/extract
                    ?platform=12&org_id=100&date_range=weekly
                                │
             ┌──────────────────▼─────────────────────────────┐
             │  DB READ chain:                                 │
             │  INTEGRATION (token_type=2) → channel_id=2     │
             │  SOCIAL (id=2) → page_access_token, act_id     │
             │                                                 │
             │  act_id = "act_765709165513273"                 │
             │  access_token = PAGE_TOKEN                      │
             └──────────────────┬─────────────────────────────┘
                                │
          ┌─────────────────────┼─────────────────────────────┐
          │                     │                             │
          ▼                     ▼                             ▼
   [Account Level]      [Campaign Level]            [AdSet Level]
   FB API call 1        FB API call 2               FB API call 3
   level=account        level=campaign              level=adset
   limit=500            limit=500, paginate         limit=500, paginate
          │                     │                             │
          ▼                     ▼                             ▼
   DB WRITE:            DB WRITE (per campaign):     DB WRITE (per adset):
   fb_accounts          fb_campaigns                 fb_adsets
   UPSERT by            UPSERT by                    UPSERT by
   (org_id,account_id)  (org_id,campaign_id)         (org_id,adset_id)
          │                     │                             │
          ▼                     ▼                             ▼
   fb_account_insights  fb_campaign_insights         fb_adset_insights
   UPSERT by            UPSERT by                    UPSERT by
   (org_id,account_id,  (org_id,campaign_id,         (org_id,adset_id,
    date_start,date_stop) date_start,date_stop)        date_start,date_stop)
          │                     │                             │
          └─────────────────────┴─────────────────────────────┘
                                │
                         ┌──────▼──────────────────────────────────┐
                         │  Also FB API call 4: level=ad           │
                         │  UPSERT → fb_ads (per ad)               │
                         └──────┬──────────────────────────────────┘
                                │
             ┌──────────────────▼─────────────────────────────┐
             │  AUTO: Register repeated job if not exists      │
             │                                                 │
             │  DB WRITE:                                      │
             │  JOB + REPEATED_JOB + JOB_ARGUMENTS            │
             │  ┌───────────────────────────────────────────┐  │
             │  │ class = FacebookRepeatedSyncJob           │  │
             │  │ repeat = EVERY_TWO_HOURS                  │  │
             │  │ starts = now + 3 minutes                  │  │
             │  │ org_id = 100                              │  │
             │  └───────────────────────────────────────────┘  │
             └─────────────────────────────────────────────────┘
                                │
                         ┌──────▼────────────────────────────────┐
                         │  STATE: 7 tables populated            │
                         │  Auto-sync job registered             │
                         │  Next sync in 3 minutes              │
                         └──────────────────────────────────────┘

─────────────────────────────────────────────────────────────────────
Every 2 Hours: FacebookRepeatedSyncJob
─────────────────────────────────────────────────────────────────────

  Scheduler triggers FacebookRepeatedSyncJob.run()
                           │
         ┌─────────────────▼────────────────────────────────┐
         │  DB READ: job_arguments by jobId                  │
         │  → orgId=100, userId=1                            │
         │                                                   │
         │  Calculate window:                                │
         │  startTime = now - 2 hours (epoch ms)            │
         │  (incremental sync, not full re-fetch)           │
         └─────────────────┬────────────────────────────────┘
                           │
         Same 4 API calls + same 7 UPSERT writes as manual extract
         (rows updated if changed, new rows inserted if new data)
                           │
                   ┌───────▼──────────────────────────────┐
                   │  return true  → job marked SUCCESS   │
                   │  return false → job marked FAILED    │
                   │               → scheduler retries    │
                   └──────────────────────────────────────┘
```

---

## LIFECYCLE 3 — Lead Gen Sync (Daily at 9 AM)

```
  Scheduler triggers FacebookLeadSyncJob.run()
  (every org has its own scheduled time — 9 AM in org's local timezone)
                           │
         ┌─────────────────▼────────────────────────────────┐
         │  DB READ: job_arguments → orgId=100              │
         │  DB READ: INTEGRATION (token_type=2) → page row  │
         │  DB READ: SOCIAL → page_access_token             │
         └─────────────────┬────────────────────────────────┘
                           │
         ┌─────────────────▼────────────────────────────────┐
         │  FB API: GET /v24.0/{page_id}/leadgen_forms      │
         │  ?fields=id,name&limit=100                       │
         │                                                   │
         │  Paginate: if response.paging.next exists        │
         │  → fetch again with &after={cursor}              │
         │  Until: no more pages                            │
         │                                                   │
         │  Result: [ {id: "form_111"}, {id: "form_222"} ]  │
         └─────────────────┬────────────────────────────────┘
                           │
                    For each form:
                           │
         ┌─────────────────▼────────────────────────────────┐
         │  DB READ: last_synced_at for this form            │
         │  (from facebook_lead_forms table — if improved)  │
         │  OR: use a fixed lookback window (e.g. 24h ago)  │
         │                                                   │
         │  FB API: GET /v24.0/{form_id}/leads              │
         │  ?fields=created_time,id,ad_id,form_id           │
         │  &filtering=[                                     │
         │    {"field":"time_created",                       │
         │     "operator":"GREATER_THAN",                    │
         │     "value": last_sync_unix_ts},                  │
         │    {"field":"time_created",                       │
         │     "operator":"LESS_THAN",                       │
         │     "value": now_unix_ts}                         │
         │  ]                                                │
         │  &limit=100                                       │
         │                                                   │
         │  Paginate: repeat until no cursor.next            │
         └─────────────────┬────────────────────────────────┘
                           │
         ┌─────────────────▼────────────────────────────────┐
         │  For each lead:                                   │
         │  DB WRITE: INSERT lead data                       │
         │  DB WRITE: UPDATE facebook_lead_forms             │
         │            SET last_synced_at = now()             │
         └──────────────────────────────────────────────────┘
```

---

## LIFECYCLE 4 — Token Lifecycle (Current vs. Should Be)

```
─────────────────────────────────────────────────────────────────────
CURRENT (BROKEN) TOKEN LIFECYCLE
─────────────────────────────────────────────────────────────────────

  Day 0: OAuth completes
         SOCIAL.access_token = "EAA..."
         SOCIAL.at_expiry    = NULL  ← Bug: never stored
                    │
                    │  (60 days pass silently)
                    │
  Day 60: Token expires on Facebook's side
           SOCIAL.at_expiry = NULL → check never runs
           Token refresh NEVER triggered
                    │
                    │  (next API call)
                    │
  Day 61: FacebookApiClientServe calls Facebook
           Facebook returns: { "error": { "code": 190,
                              "message": "Invalid OAuth access token" } }
           App throws Exception
           Job fails, returns false
           ← No user-facing error, no recovery

─────────────────────────────────────────────────────────────────────
SHOULD BE (CORRECT) TOKEN LIFECYCLE
─────────────────────────────────────────────────────────────────────

  Day 0: OAuth completes
         facebook_connections.access_token    = "EAA..."
         facebook_connections.token_expiry_ms = 1760000000000  ← stored
                    │
         Every 2h sync / every daily sync:
                    │
         ┌──────────▼─────────────────────────────────────┐
         │  Before API call:                              │
         │  Check: token_expiry_ms < now + 7 days?       │
         │  (7-day buffer = extend before it expires)     │
         │                                                │
         │  YES → call refreshTokenRequest():             │
         │    GET /v21.0/oauth/access_token               │
         │    ?grant_type=fb_exchange_token               │
         │    &client_id=...&client_secret=...            │
         │    &fb_exchange_token=CURRENT_TOKEN            │
         │    ← { access_token: "EAANew...",              │
         │        expires_in: 5183944 }                   │
         │                                                │
         │  DB WRITE:                                     │
         │  UPDATE facebook_connections                   │
         │  SET access_token = "EAANew...",               │
         │      token_expiry_ms = now + (5183944*1000)   │
         │  WHERE org_id = 100                            │
         │                                                │
         │  NO → use existing token as-is                │
         └────────────────────────────────────────────────┘
                    │
         Token always valid → API calls always succeed
```

---

## LIFECYCLE 5 — Data Query and Export

```
  User requests data (3 modes after extraction):
                           │
          ┌────────────────┼──────────────────────────┐
          │                │                          │
          ▼                ▼                          ▼
  ?action=merged-data  ?action=export-csv   ?action=export-excel
          │                │                          │
  DB READ: JOIN all 7      │                          │
  tables by org_id         Same as merged-data        Same as merged-data
  + date_range filter      → write to CSV writer      → write to Excel
          │                │                          │
          ▼                ▼                          ▼
  JSON array response   text/csv download     .xlsx download
  (all levels merged)                         (7 sheets, one per table)
  
  No DB writes in any of these 3 modes — pure reads.
```

---

## LIFECYCLE 6 — Reconnect / Re-auth Flow

```
  User disconnects Facebook or token becomes invalid
  User clicks "Reconnect" → GET /auth/facebook?org_id=100
                                      │
                   ┌──────────────────▼──────────────────────────┐
                   │  OAuth flow runs again                      │
                   │  New access_token received from Facebook    │
                   │                                             │
                   │  storeClientAccessToken():                  │
                   │  Check: SOCIAL WHERE Account_Id = FB_USER   │
                   │         ← row EXISTS (id=1)                 │
                   │                                             │
                   │  DB WRITE: UPDATE SOCIAL (not INSERT)       │
                   │  SET access_token = new_token,             │
                   │      modified_time = now()                  │
                   │  WHERE Account_Id = FB_USER_ID             │
                   │                                             │
                   │  saveOrUpdateChannelsInfo():               │
                   │  Check: INTEGRATION WHERE channel_type=12  │
                   │         AND org_id=100 AND token_type=1    │
                   │         ← row EXISTS (id=1)                 │
                   │                                             │
                   │  DB WRITE: UPDATE INTEGRATION              │
                   │  SET modified_time=now()                    │
                   │  (channel_id stays the same → same token row)│
                   └─────────────────────────────────────────────┘
                                      │
                   ┌──────────────────▼──────────────────────────┐
                   │  STATE: Token refreshed                     │
                   │  Pages and ad accounts UNCHANGED            │
                   │  Scheduled jobs UNCHANGED (still running)   │
                   │  No re-selection of pages/accounts needed   │
                   └─────────────────────────────────────────────┘
```

---

## LIFECYCLE 7 — Failure and Recovery Paths

```
FAILURE: Facebook API Rate Limit (HTTP 429)
──────────────────────────────────────────
  FacebookApiClientServe.makeApiCallWithRetry()
          │
          ├── Attempt 1 fails with 429
          │   Sleep 2000ms
          ├── Attempt 2 fails with 429
          │   Sleep 4000ms
          ├── Attempt 3 fails with 429
          │   Sleep 8000ms (not attempted, threshold reached)
          │
          └── throw Exception("API call failed after 3 attempts")
                    │
              FacebookAdsAction catches → returns error JSON
              Scheduled job catches → return false → job marked FAILED
              DB: 7 tables NOT updated for this run
              Scheduler: rescheduled for next 2-hour window automatically

──────────────────────────────────────────────────────────────────────
FAILURE: Page not configured (user skipped /facebook/pages/store)
──────────────────────────────────────────────────────────────────────
  FacebookAdAccountTokenServe:
  channel.getChannelsInfoByTokenType(12, orgId, 2) → null
          │
          └── throw "No Facebook page found for org_id=100.
                     Please connect a page first."
              HTTP 500 returned to client
              No DB write attempted

──────────────────────────────────────────────────────────────────────
FAILURE: Token expired (current broken behavior)
──────────────────────────────────────────────────────────────────────
  Facebook returns: { error: { code: 190, type: OAuthException } }
          │
          └── HttpURLRequest throws Exception("190...")
              FacebookApiClientServe: not a 429 → throw immediately
              FacebookRepeatedSyncJob.run() → catches → return false
              Job status: FAILED
              Next run: 2 hours later (will fail again, forever)
              User: never notified, integration silently dead

──────────────────────────────────────────────────────────────────────
FAILURE: Token expired (improved behavior — after Fix 1 and Fix 2)
──────────────────────────────────────────────────────────────────────
  Before API call: check token_expiry_ms < now + 7 days
          │
          └── YES: call refreshTokenRequest()
                   → GET /v21.0/oauth/access_token?grant_type=fb_exchange_token...
                   → DB WRITE: UPDATE facebook_connections SET access_token=new
                   → continue with API call using new token

──────────────────────────────────────────────────────────────────────
FAILURE: Scheduler job already exists (duplicate registration attempt)
──────────────────────────────────────────────────────────────────────
  FacebookPageTokenAction.writeAction():
  JobArgumentsRepository.getJobArguments(FACEBOOK_LEAD_SYNC_JOB, orgId)
          │
          ├── job EXISTS → log warning, skip registration
          │   DB: no duplicate job created
          │
          └── job NOT exists → schedule and INSERT job rows
```

---

## Complete DB State At Every Stage

```
STAGE                   SOCIAL      INTEGRATION   7 ADS TABLES   JOBS
──────────────────────────────────────────────────────────────────────
Before any setup        0 rows      0 rows        0 rows         0 rows
After OAuth callback    1 row       1 row          0 rows         0 rows
                        (user tok)  (token_type=1)
After page store        2 rows      2 rows         0 rows         1 job
                        (+page tok) (+token_type=2)              (lead sync)
After adaccount store   2 rows*     2 rows         0 rows         1 job
                        (*page row  (unchanged)                  (unchanged)
                        updated with
                        ad_account_id)
After first extract     2 rows      2 rows         N rows each    2 jobs
                                                                 (+ads sync)
After first auto-sync   2 rows      2 rows         UPSERTED       2 jobs
(2h later)                                         (same rows
                                                   updated)
After 2nd day           2 rows      2 rows         growing        2 jobs
lead sync ran                                      (leads added)
After token expiry      2 rows      2 rows         STALE          2 jobs
(day 60+, bug)          (dead token)               (not updated)  (failing)
After reconnect         2 rows      2 rows         still there    2 jobs
(re-auth)               (new token) (updated)      (resumes)      (resume)
```

---

## Lifecycle State Machine (Simple View)

```
[UNCONNECTED]
     │
     │ GET /auth/facebook + callback
     ▼
[OAUTH_DONE]  ──── token expires (day 60) ──► [TOKEN_EXPIRED] ──► re-auth ──┐
     │                                               │                       │
     │ POST /pages/store                             │ 2h job fails forever  │
     ▼                                               ▼                       │
[PAGE_SELECTED]  ◄────────────────────── [SILENTLY_BROKEN] ◄────────────────┘
     │
     │ POST /adaccounts/store
     ▼
[AD_ACCOUNT_SELECTED]
     │
     │ GET /facebook-ads/extract
     ▼
[EXTRACTING] ──► success ──► [DATA_AVAILABLE]
     │               │              │
     │           7 tables        export/query
     │           populated        (CSV/JSON/Excel)
     │
     └──► fail (rate limit) ──► retry in 2h ──► [EXTRACTING]
                                                      │
                                              3 retries fail
                                                      │
                                              [EXTRACTION_FAILED]
                                              (manual re-trigger needed)
```
