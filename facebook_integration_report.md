# Facebook Integration — Full API & Lifecycle Report

> **Project**: Centilio Reports (Struts 2 / Java)
> **Date**: 2026-04-10
> **Coverage**: OAuth 2.0 flow · Lead Gen · Ad Accounts · Ads Insights · Scheduled Jobs

---

## Table of Contents

1. [Architecture Overview](#1-architecture-overview)
2. [Facebook API Endpoints Reference](#2-facebook-api-endpoints-reference)
3. [Internal App Routes Reference](#3-internal-app-routes-reference)
4. [Complete OAuth Lifecycle Flow](#4-complete-oauth-lifecycle-flow)
5. [Lead Gen Lifecycle Flow](#5-lead-gen-lifecycle-flow)
6. [Ad Accounts Lifecycle Flow](#6-ad-accounts-lifecycle-flow)
7. [Ads Insights Extraction Lifecycle](#7-ads-insights-extraction-lifecycle)
8. [Scheduled Jobs](#8-scheduled-jobs)
9. [Database Tables](#9-database-tables)
10. [Constants & Field Mappings](#10-constants--field-mappings)
11. [Security & Error Handling](#11-security--error-handling)
12. [File Map](#12-file-map)

---

## 1. Architecture Overview

```
┌─────────────────────────────────────────────────────────┐
│  BROWSER / CLIENT                                       │
│  User clicks "Connect Facebook"                         │
└──────────────────────┬──────────────────────────────────┘
                       │ GET /auth/facebook?org_id=X
                       ▼
┌─────────────────────────────────────────────────────────┐
│  CENTILIO REPORTS APP  (Struts 2 on Tomcat 9.0.78)     │
│                                                         │
│  ┌─── Actions ───────────────────────────────────────┐  │
│  │ FacebookAuthRequestAction                         │  │
│  │ FacebookCallBackAction                            │  │
│  │ FacebookPagesListAction                           │  │
│  │ FacebookPageTokenAction                           │  │
│  │ FacebookAdAccountsListAction                      │  │
│  │ FacebookAdAccountTokenAction                      │  │
│  │ FacebookAdsAction                                 │  │
│  └───────────────────────────────────────────────────┘  │
│                                                         │
│  ┌─── Services ──────────────────────────────────────┐  │
│  │ FacebookLeadgenOauth                              │  │
│  │ FacebookPagesListServe                            │  │
│  │ FacebookPageTokenServe                            │  │
│  │ FacebookAdAccountsListServe                       │  │
│  │ FacebookAdAccountTokenServe                       │  │
│  │ FacebookAdsServe                                  │  │
│  │ FacebookApiClientServe                            │  │
│  └───────────────────────────────────────────────────┘  │
│                                                         │
│  ┌─── Repositories ──────────────────────────────────┐  │
│  │ SocialRepository (OAuth tokens)                   │  │
│  │ FacebookAdsReportRepository                       │  │
│  │ FacebookAccountRepository                         │  │
│  │ FacebookAccountInsightsRepository                 │  │
│  │ FacebookCampaignRepository                        │  │
│  │ FacebookCampaignInsightsRepository                │  │
│  │ FacebookAdRepository                              │  │
│  │ FacebookAdSetRepository                           │  │
│  │ FacebookAdSetInsightsRepository                   │  │
│  └───────────────────────────────────────────────────┘  │
│                                                         │
└──────────────────────┬──────────────────────────────────┘
                       │
          ┌────────────┼────────────┐
          ▼            ▼            ▼
    PostgreSQL    Facebook       Centilio
    (storage)    Graph API        IAM
```

---

## 2. Facebook API Endpoints Reference

### 2.1 OAuth Endpoints

| # | URL | Method | Purpose |
|---|-----|--------|---------|
| 1 | `https://www.facebook.com/v21.0/dialog/oauth` | GET (browser redirect) | Show user consent screen |
| 2 | `https://graph.facebook.com/v21.0/oauth/access_token` | GET | Exchange auth code → access token |
| 3 | `https://graph.facebook.com/me` | GET | Fetch user profile (name, picture, id) |

**OAuth dialog parameters:**
```
client_id      = YOUR_FACEBOOK_APP_ID
redirect_uri   = https://c8c5ca49165b.ngrok-free.app/reports/callback/facebook
state          = AES_ENCRYPTED({ user_id, org_id })
config_id      = 757427340533350  ← Facebook Login for Business config (controls scopes)
```

---

### 2.2 Pages Endpoint

| # | URL | Method | Fields Requested |
|---|-----|--------|-----------------|
| 4 | `https://graph.facebook.com/{facebook_user_id}/accounts` | GET | `id, name, picture, pagetoken, access_token` |

---

### 2.3 Ad Accounts Endpoint

| # | URL | Method | Fields Requested |
|---|-----|--------|-----------------|
| 5 | `https://graph.facebook.com/v19.0/{facebook_user_id}/adaccounts` | GET | `id, account_id, name, account_status, currency, timezone_name` |

---

### 2.4 Ads Insights Endpoint

| # | URL | Method | Purpose |
|---|-----|--------|---------|
| 6 | `https://graph.facebook.com/v19.0/{act_XXXXXXX}/insights` | GET | Fetch performance metrics at 4 levels |

**Level → Fields mapping:**

| Level | `level` param | Fields |
|-------|--------------|--------|
| Account | `account` | `impressions, clicks, spend, reach, frequency, ctr, cpc, cpm, actions, cost_per_action_type, date_start, date_stop` |
| Campaign | `campaign` | `campaign_id, campaign_name` + account fields |
| AdSet | `adset` | `adset_id, adset_name` + campaign fields |
| Ad | `ad` | `ad_id, ad_name` + adset fields |

**Pagination:** `limit=500`, cursor-based via `after` parameter.

**Rate limit handling:** 3 retries with exponential backoff: 2s → 4s → 8s.

---

### 2.5 Lead Gen Endpoints

| # | URL | Method | Purpose |
|---|-----|--------|---------|
| 7 | `https://graph.facebook.com/v24.0/{page_id}/leadgen_forms` | GET | List all Lead Gen forms for a page |
| 8 | `https://graph.facebook.com/v24.0/{form_id}/leads` | GET | Fetch leads with time-range filter |
| 9 | `https://graph.facebook.com/v24.0/{form_id}` | GET | Fetch form metadata/questions |

**Leads filtering (time-based):**
```json
[
  { "field": "time_created", "operator": "GREATER_THAN", "value": 1700000000 },
  { "field": "time_created", "operator": "LESS_THAN",    "value": 1700086400 }
]
```

**Lead fields requested:** `created_time, id, ad_id, form_id`
**Pagination:** `limit=100`, cursor-based.

---

## 3. Internal App Routes Reference

All routes are registered in `src/struts.xml` and `src/struts-facebook-ads.xml`.

| Method | Route | Action Class | Description |
|--------|-------|--------------|-------------|
| GET | `/auth/facebook?org_id=X` | `FacebookAuthRequestAction` | Step 1 of OAuth — return FB dialog URL |
| GET | `/callback/facebook?code=X&state=Y` | `FacebookCallBackAction` | Step 2 of OAuth — handle FB redirect |
| GET | `/facebook/pages/list?org_id=X&type=12` | `FacebookPagesListAction` | List FB pages for org |
| POST | `/facebook/pages/store` | `FacebookPageTokenAction` | Save page token + schedule daily sync |
| GET | `/facebook/adaccounts/list?org_id=X&type=12` | `FacebookAdAccountsListAction` | List ad accounts |
| POST | `/facebook/adaccounts/store` | `FacebookAdAccountTokenAction` | Save selected ad account |
| GET | `/facebook-ads/extract?platform=12&org_id=X&date_range=Y` | `FacebookAdsAction` | Extract + store ads insights |
| GET | `/facebook-ads/extract?action=merged-data&org_id=X&date_range=Y` | `FacebookAdsAction` | Get unified JSON data |
| GET | `/facebook-ads/extract?action=export-csv&org_id=X&date_range=Y` | `FacebookAdsAction` | Download CSV |
| GET | `/facebook-ads/extract?action=export-excel&org_id=X&date_range=Y` | `FacebookAdsAction` | Download Excel (7 sheets) |

---

## 4. Complete OAuth Lifecycle Flow

```
USER BROWSER                  CENTILIO APP                    FACEBOOK
     │                              │                              │
     │  GET /auth/facebook          │                              │
     │  ?org_id=100                 │                              │
     │─────────────────────────────►│                              │
     │                              │                              │
     │                              │ 1. Load facebook_leadgen.    │
     │                              │    properties                │
     │                              │                              │
     │                              │ 2. Build state param:        │
     │                              │    { user_id, org_id }       │
     │                              │    → AES encrypt             │
     │                              │                              │
     │                              │ 3. Construct dialog URL:     │
     │                              │    facebook.com/v21.0/       │
     │                              │    dialog/oauth?             │
     │                              │    client_id=...             │
     │                              │    &redirect_uri=...         │
     │                              │    &state=ENCRYPTED          │
     │                              │    &config_id=...            │
     │                              │                              │
     │◄─────────────────────────────│                              │
     │  Response: { auth_url: "..." }                              │
     │                              │                              │
     │  [Frontend redirects user to auth_url]                      │
     │─────────────────────────────────────────────────────────────►
     │                              │      Show consent screen     │
     │                              │      User clicks Allow       │
     │◄─────────────────────────────────────────────────────────────
     │                              │                              │
     │  GET /callback/facebook      │                              │
     │  ?code=AUTH_CODE             │                              │
     │  &state=ENCRYPTED_STATE      │                              │
     │─────────────────────────────►│                              │
     │                              │                              │
     │                              │ 4. Decrypt state             │
     │                              │    → recover user_id, org_id │
     │                              │                              │
     │                              │ 5. Token exchange:           │
     │                              │    GET /v21.0/               │
     │                              │    oauth/access_token        │
     │                              │    ?client_id=...            │
     │                              │    &client_secret=...        │
     │                              │    &code=AUTH_CODE           │
     │                              │    &redirect_uri=...         │
     │                              │─────────────────────────────►│
     │                              │◄─────────────────────────────│
     │                              │  { access_token, expires_in }│
     │                              │                              │
     │                              │ 6. Fetch user profile:       │
     │                              │    GET /me                   │
     │                              │    ?access_token=...         │
     │                              │    &fields=picture,name      │
     │                              │─────────────────────────────►│
     │                              │◄─────────────────────────────│
     │                              │  { id, name, picture.url }   │
     │                              │                              │
     │                              │ 7. Store to CHANNELS table:  │
     │                              │    - access_token            │
     │                              │    - expires_in              │
     │                              │    - account_id (FB user id) │
     │                              │    - profile_name            │
     │                              │    - profile_url             │
     │                              │    - org_id                  │
     │                              │    - channel_type = 12       │
     │                              │                              │
     │◄─────────────────────────────│                              │
     │  { success: true }           │                              │
```

### Token Expiry & Refresh

```
Before every API call:
  1. Load token from CHANNELS (by org_id + type=12)
  2. Check at_expiry timestamp
     ├── NOT expired → use token as-is
     └── EXPIRED → call refreshTokenRequest(refresh_token)
                   → POST new token, UPDATE CHANNELS table
```

---

## 5. Lead Gen Lifecycle Flow

```
                    [After OAuth complete]
                           │
                    GET /facebook/pages/list
                           │
                    ┌──────▼──────────────────────────────┐
                    │ Load user access token from DB       │
                    │ Call: GET /me → get facebook_user_id │
                    │ Call: GET /{user_id}/accounts        │
                    │ Return list of pages to frontend     │
                    └──────────────────────────────────────┘
                           │ User selects a page
                    POST /facebook/pages/store
                           │
                    ┌──────▼──────────────────────────────┐
                    │ Save page_id + page access_token     │
                    │ to database                          │
                    │                                      │
                    │ Schedule daily job:                  │
                    │  FacebookLeadSyncJob                 │
                    │  → EVERY_DAY at 9 AM (org timezone)  │
                    │  → NEVER_EXPIRES                     │
                    └──────────────────────────────────────┘
                           │
                    ┌──────▼────────────────────── DAILY JOB ──┐
                    │ 1. Load page access token from DB         │
                    │                                           │
                    │ 2. Fetch Lead Gen forms:                  │
                    │    GET /v24.0/{page_id}/leadgen_forms     │
                    │    → paginate until no more (limit=100)   │
                    │                                           │
                    │ 3. For each form:                         │
                    │    Fetch new leads since last sync:       │
                    │    GET /v24.0/{form_id}/leads             │
                    │    ?filtering=[{time_created GREATER_THAN │
                    │    last_sync_ts, LESS_THAN now}]          │
                    │    → paginate until no more (limit=100)   │
                    │                                           │
                    │ 4. Store each lead to database            │
                    │    Update last_sync_ts                    │
                    └───────────────────────────────────────────┘
```

---

## 6. Ad Accounts Lifecycle Flow

```
                    [After OAuth complete]
                           │
                    GET /facebook/adaccounts/list
                    ?org_id=X&type=12
                           │
                    ┌──────▼──────────────────────────────┐
                    │ Load user access token from DB       │
                    │ Fetch facebook_user_id from stored   │
                    │ account_id in CHANNELS               │
                    │                                      │
                    │ Call:                                │
                    │ GET /v19.0/{user_id}/adaccounts      │
                    │ ?fields=id,account_id,name,          │
                    │         account_status,currency,     │
                    │         timezone_name                │
                    │                                      │
                    │ Return list to frontend              │
                    └──────────────────────────────────────┘
                           │ User selects account(s)
                    POST /facebook/adaccounts/store
                           │
                    ┌──────▼──────────────────────────────┐
                    │ Save account_id + account_name       │
                    │ to database                          │
                    │ (linked to org_id)                   │
                    └──────────────────────────────────────┘
                           │
                    Ready for ads extraction
```

---

## 7. Ads Insights Extraction Lifecycle

```
GET /facebook-ads/extract
?platform=12&org_id=X&date_range=weekly
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│ FacebookAdsAction.readAction()                          │
│   → FacebookAdsServe.extractAndStoreAdsData(orgId, ...)│
└─────────────────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│ For each configured ad account (8 hardcoded act_IDs):  │
│                                                         │
│   ┌─── Level 1: ACCOUNT ──────────────────────────────┐ │
│   │ GET /v19.0/{act_ID}/insights                      │ │
│   │ ?level=account                                    │ │
│   │ &fields=impressions,clicks,spend,reach,           │ │
│   │         frequency,ctr,cpc,cpm,                    │ │
│   │         actions,cost_per_action_type,             │ │
│   │         date_start,date_stop                      │ │
│   │ &date_preset=this_week                            │ │
│   │ &limit=500                                        │ │
│   │ → Upsert into fb_accounts + fb_account_insights  │ │
│   └───────────────────────────────────────────────────┘ │
│                                                         │
│   ┌─── Level 2: CAMPAIGN ─────────────────────────────┐ │
│   │ GET /v19.0/{act_ID}/insights                      │ │
│   │ ?level=campaign                                   │ │
│   │ &fields=campaign_id,campaign_name + account fields│ │
│   │ → Upsert into fb_campaigns + fb_campaign_insights │ │
│   └───────────────────────────────────────────────────┘ │
│                                                         │
│   ┌─── Level 3: ADSET ────────────────────────────────┐ │
│   │ GET /v19.0/{act_ID}/insights                      │ │
│   │ ?level=adset                                      │ │
│   │ &fields=adset_id,adset_name + campaign fields     │ │
│   │ → Upsert into fb_adsets + fb_adset_insights       │ │
│   └───────────────────────────────────────────────────┘ │
│                                                         │
│   ┌─── Level 4: AD ────────────────────────────────── ┐ │
│   │ GET /v19.0/{act_ID}/insights                      │ │
│   │ ?level=ad                                         │ │
│   │ &fields=ad_id,ad_name + adset fields              │ │
│   │ → Upsert into fb_ads                              │ │
│   └───────────────────────────────────────────────────┘ │
│                                                         │
│   Repeat for next ad account...                         │
└─────────────────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│ Pagination loop per level:                              │
│   while (response has "next" cursor):                   │
│     GET same URL with &after={cursor}                   │
│     append results                                      │
└─────────────────────────────────────────────────────────┘
          │
          ▼
┌─────────────────────────────────────────────────────────┐
│ Data Export Modes:                                      │
│                                                         │
│  action=merged-data                                     │
│    → JOIN all 7 tables → return unified JSON            │
│                                                         │
│  action=export-csv                                      │
│    → merged JSON → CSV download                         │
│                                                         │
│  action=export-excel                                    │
│    → merged data → Excel file (7 sheets):              │
│       Sheet 1: Account Master                          │
│       Sheet 2: Campaign Master                         │
│       Sheet 3: AdSet Master                            │
│       Sheet 4: Ads Master                              │
│       Sheet 5: Account Insights                        │
│       Sheet 6: Campaign Insights                       │
│       Sheet 7: AdSet Insights                          │
└─────────────────────────────────────────────────────────┘
```

### Date Range Mapping

| `date_range` param | Facebook `date_preset` |
|--------------------|------------------------|
| `today` | `today` |
| `weekly` | `this_week` |
| `monthly` | `this_month` |

---

## 8. Scheduled Jobs

### Job 1 — FacebookLeadSyncJob (Lead Gen)

| Property | Value |
|----------|-------|
| Class | `com.centilio.reports.job.FacebookLeadSyncJob` |
| Type | `FACEBOOK_LEAD_SYNC_JOB` |
| Schedule | Every day at 9 AM (org's timezone) |
| Starts | Tomorrow after page is stored |
| Expires | Never |
| Triggered by | POST `/facebook/pages/store` |

**What it does:**
1. Load page access token from DB
2. Call `/v24.0/{page_id}/leadgen_forms` → paginate all forms
3. For each form → call `/v24.0/{form_id}/leads` with `time_created > last_sync` filter
4. Store new leads, update last sync timestamp

---

### Job 2 — FacebookRepeatedSyncJob (Ads Data)

| Property | Value |
|----------|-------|
| Class | `com.centilio.reports.job.FacebookRepeatedSyncJob` |
| Schedule | Every 2 hours |

**What it does:**
- Calls the ads insights extraction flow for all org ad accounts
- Updates all 7 ads tables

---

## 9. Database Tables

| Table | Purpose | Key Columns |
|-------|---------|-------------|
| `CHANNELS` | OAuth tokens for all integrations | `id, org_id, channel_type, access_token, at_expiry, refresh_token, account_id, profile_name, profile_url` |
| `fb_accounts` | Ad account master | `account_id, account_name, org_id` |
| `fb_campaigns` | Campaign master | `campaign_id, campaign_name, account_id` |
| `fb_adsets` | AdSet master | `adset_id, adset_name, campaign_id` |
| `fb_ads` | Individual ad master | `ad_id, ad_name, adset_id` |
| `fb_account_insights` | Account performance metrics | `account_id, impressions, clicks, spend, reach, ctr, cpc, cpm, date_start, date_stop` |
| `fb_campaign_insights` | Campaign performance metrics | `campaign_id, impressions, clicks, spend, ...` |
| `fb_adset_insights` | AdSet performance metrics | `adset_id, impressions, clicks, spend, ...` |
| `facebook_ads_report` | Unified report (155 fields) | `account_id, campaign_id, adset_id, ad_id, report_range_type, ...` |
| `REPEATED_JOB` | Scheduler table for recurring jobs | `job_class, repeat_type, next_run_time, org_id` |

---

## 10. Constants & Field Mappings

### Action Type Constants (used for `actions` field parsing)

| Constant | Facebook Action Type |
|----------|---------------------|
| `LEAD` | `lead` |
| `LINK_CLICK` | `link_click` |
| `PAGE_ENGAGEMENT` | `page_engagement` |
| `VIDEO_VIEW` | `video_view` |
| `POST_ENGAGEMENT` | `post_engagement` |
| `PURCHASE` | `purchase` |
| `COMPLETE_REGISTRATION` | `complete_registration` |
| `ADD_TO_CART` | `add_to_cart` |
| `INITIATE_CHECKOUT` | `initiate_checkout` |
| `SUBMIT_APPLICATION` | `submit_application` |
| `LANDING_PAGE_VIEW` | `landing_page_view` |
| `CONVERSION` | `conversion` |
| `APP_INSTALL` | `app_install` |
| `MESSAGING_CONVERSATION_STARTED` | `onsite_conversion.messaging_conversation_started_7d` |

### Hardcoded Ad Account IDs (FacebookAdsConstants.java)

```
act_765709165513273
act_3618845385089076
act_609270634930049
act_1997133787485259
act_627205410189894
act_1245867203713875
act_616377504178667
act_2510218309321787
```

> These are the 8 accounts with spend > 0 that the app syncs.

### Configuration Properties File: `src/crm_props/facebook_leadgen.properties`

| Key | Value |
|-----|-------|
| `client_id` | `YOUR_FACEBOOK_APP_ID` |
| `client_secret` | `YOUR_FACEBOOK_APP_SECRET` |
| `redirect_uri` | `https://c8c5ca49165b.ngrok-free.app/reports/callback/facebook` |
| `config_id` | `757427340533350` |
| `instagram_config_id` | *(not configured)* |

---

## 11. Security & Error Handling

### CSRF Protection
- OAuth `state` parameter = AES-encrypted JSON `{ "user_id": X, "org_id": Y }`
- Decrypted and verified on callback before processing

### Rate Limiting (Ads API)
- HTTP 429 detected from error message
- Retry strategy: 3 attempts, exponential backoff (2s → 4s → 8s)
- Throws exception after all retries exhausted

### Token Validation
- Before every API call: check `at_expiry` field in CHANNELS table
- If expired: call `refreshTokenRequest(refresh_token)` and update DB
- If refresh also fails: return error response to client

### Input Security
- Security rules defined in `src/security-facebook-ads.json`
- All request params validated via `WebSecurityValidator` before reaching action classes

---

## 12. File Map

```
src/
├── com/centilio/reports/
│   ├── integration/
│   │   └── action/
│   │       ├── FacebookAuthRequestAction.java     ← GET /auth/facebook
│   │       ├── FacebookCallBackAction.java         ← GET /callback/facebook
│   │       ├── FacebookPagesListAction.java        ← GET /facebook/pages/list
│   │       ├── FacebookPageTokenAction.java        ← POST /facebook/pages/store
│   │       ├── FacebookAdAccountsListAction.java   ← GET /facebook/adaccounts/list
│   │       ├── FacebookAdAccountTokenAction.java   ← POST /facebook/adaccounts/store
│   │       ├── FacebookAdsAction.java              ← GET /facebook-ads/extract
│   │       └── FacebookAdsExportAction.java        ← (commented out)
│   │
│   ├── services/
│   │   ├── FacebookLeadgenOauth.java               ← OAuth2 implementation
│   │   ├── FacebookPagesListServe.java             ← Pages list logic
│   │   ├── FacebookPageTokenServe.java             ← Page token storage
│   │   ├── FacebookAdAccountsListServe.java        ← Ad accounts list logic
│   │   ├── FacebookAdAccountTokenServe.java        ← Ad account storage
│   │   ├── FacebookAdsServe.java                   ← Main ads extraction service
│   │   └── FacebookApiClientServe.java             ← HTTP client with retry
│   │
│   ├── repository/
│   │   ├── FacebookAdsReportRepository.java
│   │   ├── FacebookAccountRepository.java
│   │   ├── FacebookAccountInsightsRepository.java
│   │   ├── FacebookCampaignRepository.java
│   │   ├── FacebookCampaignInsightsRepository.java
│   │   ├── FacebookAdRepository.java
│   │   ├── FacebookAdSetRepository.java
│   │   └── FacebookAdSetInsightsRepository.java
│   │
│   ├── model/
│   │   ├── FacebookAdsReportModel.java             ← 155-field unified model
│   │   ├── FacebookAccountModel.java
│   │   ├── FacebookAccountInsightsModel.java
│   │   ├── FacebookCampaignModel.java
│   │   ├── FacebookCampaignInsightsModel.java
│   │   ├── FacebookAdModel.java
│   │   ├── FacebookAdSetModel.java
│   │   └── FacebookAdSetInsightsModel.java
│   │
│   ├── constants/
│   │   ├── FaceBookLeadGenConstants.java           ← App ID, secret, config IDs
│   │   ├── FacebookActionTypeConstants.java        ← Action type string constants
│   │   ├── FacebookAdsEntityConstants.java         ← DB table/column names
│   │   ├── FacebookAdsConstants.java               ← API version, field lists, account IDs
│   │   └── FacebookJobConstants.java               ← Scheduler job type constants
│   │
│   ├── util/
│   │   ├── FaceBookUrlUtils.java                   ← OAuth URL constants (v21.0)
│   │   ├── FacebookDataParserUtil.java             ← JSON response parsers
│   │   └── (integration/utils/)LeadGenUrlUtils.java ← Lead Gen URL builders (v24.0)
│   │
│   └── job/
│       ├── FacebookLeadSyncJob.java                ← Daily lead sync (9 AM)
│       └── FacebookRepeatedSyncJob.java            ← Ads sync (every 2 hrs)
│
├── struts.xml                                      ← Route registration
├── struts-facebook-ads.xml                         ← Ads route registration
├── security-facebook-ads.json                      ← Security validation rules
└── crm_props/facebook_leadgen.properties           ← OAuth credentials
```

---

*Report generated from source code analysis of the Centilio Reports project.*
*API versions in use: v21.0 (OAuth), v19.0 (Ads/Ad Accounts), v24.0 (Lead Gen)*
