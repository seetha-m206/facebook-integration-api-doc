# Facebook Integration — Connection Checklist & Dependency Map

> Before any phase works, the previous phase must be complete.
> This file shows exactly what must exist in DB before each API call can succeed.

---

## Prerequisites Check Order

```
Step 1  GET /auth/facebook              ← needs: org_id only (no DB state needed)
   ↓
Step 2  GET /callback/facebook          ← automatic (Facebook redirects here)
   ↓    writes: SOCIAL row (user), CHANNELS row (token_type=1)
   ↓
Step 3  GET /facebook/pages/list        ← needs: CHANNELS + SOCIAL rows from Step 2
   ↓
Step 4  POST /facebook/pages/store      ← needs: same as Step 3
   ↓    writes: SOCIAL row (page), CHANNELS row (token_type=2), REPEATED_JOB row
   ↓
Step 5  GET /facebook/adaccounts/list   ← needs: CHANNELS + SOCIAL rows from Step 2
   ↓
Step 6  POST /facebook/adaccounts/store ← needs: SOCIAL page row from Step 4
   ↓    updates: SOCIAL page row with ad_account_id + ad_account_name
   ↓
Step 7  GET /facebook-ads/extract       ← needs: SOCIAL page row with ad_account_id (Step 6)
        writes: 7 ads tables, 1 REPEATED_JOB row (every 2h sync)
```

---

## What Breaks If You Skip a Step

| Skipped Step | What fails | Error thrown |
|---|---|---|
| Skip Step 1-2 (OAuth) | Steps 3, 5, 6, 7 all fail | `"Facebook user account not connected for org_id=X. Please complete OAuth flow"` |
| Skip Step 4 (store page) | Steps 6 and 7 fail | `"No Facebook page found for org_id=X. Please connect a page first"` |
| Skip Step 6 (store ad account) | Step 7 fails silently or errors | `ad_account_id` is null → no account to query |

---

## Guard Clauses in Source Code

### FacebookAdAccountsListServe.java (line 39-42)
```java
if (integration == null || integration.getChannel_id() == null) {
    throw new Exception("Facebook user account not connected for org_id=" + orgId +
        ". Please complete OAuth flow first by visiting /auth/facebook?org_id=" + orgId);
}
```

### FacebookAdAccountTokenServe.java (line 43-46)
```java
if (userIntegration == null || userIntegration.getChannel_id() == null) {
    throw new Exception("Facebook user account not connected for org_id=" + orgId +
        ". Please complete OAuth flow first by visiting /auth/facebook?org_id=" + orgId);
}
```

### FacebookAdAccountTokenServe.java (line 137-139)
```java
if (pageIntegration == null || pageIntegration.getChannel_id() == null) {
    throw new Exception("No Facebook page found for org_id=" + orgId +
        ". Please connect a page first.");
}
```

---

## Token Type Reference

| `token_type` value | Meaning | Stored in SOCIAL.account_id | Has access_token |
|---|---|---|---|
| `1` | Facebook User access token | Facebook User ID (e.g. "10234567890") | Yes (user-scoped) |
| `2` | Facebook Page access token | Facebook Page ID | Yes (page-scoped) |

---

## How the System Looks Up Tokens

Every service follows this exact 2-step lookup:

```
1. CHANNELS table lookup:
   SELECT channel_id FROM CHANNELS
   WHERE channel_type = 12
   AND org_id = {orgId}
   [AND token_type = 1 or 2]
   ↓
   returns: channel_id (FK → SOCIAL.id)

2. SOCIAL table lookup:
   SELECT * FROM SOCIAL
   WHERE Id = {channel_id}
   ↓
   returns: access_token, account_id, ad_account_id, etc.
```

---

## Repeated Jobs Created During Integration Setup

| Job Class | Triggered By | Schedule | What It Does |
|---|---|---|---|
| `FacebookLeadSyncJob` | POST /facebook/pages/store | Daily at 9 AM (org timezone) | Syncs Lead Gen form submissions |
| `FacebookRepeatedSyncJob` | GET /facebook-ads/extract (first call) | Every 2 hours | Re-extracts ads insights to 7 tables |

Both jobs:
- Set `NEVER_EXPIRES` — run indefinitely
- Are idempotent — safe to trigger multiple times (upsert logic)
- Skip scheduling if job already exists for org (checked via `JobArgumentsRepository`)

---

## Quick Reference: All Backend Classes

| Layer | Class | Responsibility |
|---|---|---|
| Action | `FacebookAuthRequestAction` | GET /auth/facebook |
| Action | `FacebookCallBackAction` | GET /callback/facebook |
| Action | `FacebookPagesListAction` | GET /facebook/pages/list |
| Action | `FacebookPageTokenAction` | POST /facebook/pages/store |
| Action | `FacebookAdAccountsListAction` | GET /facebook/adaccounts/list |
| Action | `FacebookAdAccountTokenAction` | POST /facebook/adaccounts/store |
| Action | `FacebookAdsAction` | GET/POST /facebook-ads/extract |
| Service | `FacebookLeadgenOauth` | OAuth2 impl — token exchange |
| Service | `FacebookPagesListServe` | Fetch pages from FB API |
| Service | `FacebookPageTokenServe` | Match + store page tokens |
| Service | `FacebookAdAccountsListServe` | Fetch ad accounts from FB API |
| Service | `FacebookAdAccountTokenServe` | Match + store ad account to page |
| Service | `FacebookAdsServe` | Orchestrate 4-level insight extraction |
| Service | `FacebookApiClientServe` | Low-level HTTP client with retry |
| Orchestrator | `ChannelSerivesImp` | Central token management |
| Factory | `OAuth2ServiceFactory` | Returns FacebookLeadgenOauth for type=12 |
| Repository | `SocialRepository` | CRUD on SOCIAL table |
| Repository | `ChannelsRepository` | CRUD on CHANNELS table |
| Repository | `FacebookAccountRepository` | CRUD on fb_accounts |
| Repository | `FacebookCampaignRepository` | CRUD on fb_campaigns |
| Repository | `FacebookAdSetRepository` | CRUD on fb_adsets |
| Repository | `FacebookAdRepository` | CRUD on fb_ads |
| Repository | `FacebookAccountInsightsRepository` | CRUD on fb_account_insights |
| Repository | `FacebookCampaignInsightsRepository` | CRUD on fb_campaign_insights |
| Repository | `FacebookAdSetInsightsRepository` | CRUD on fb_adset_insights |
| Job | `FacebookRepeatedSyncJob` | Ads auto-sync every 2 hours |
| Job | `FacebookLeadSyncJob` | Lead Gen sync daily at 9 AM |
| Util | `FaceBookUrlUtils` | OAuth URL constants (v21.0) |
| Util | `FacebookDataParserUtil` | Parse FB API JSON responses |
| Util | `EncryptUtil` | AES encrypt/decrypt for OAuth state |
| Util | `HttpURLRequest` | All HTTP calls to Facebook |
