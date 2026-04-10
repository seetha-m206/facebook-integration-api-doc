# Improved DB Flow — What Should Change and Why

> Each improvement maps to a specific bug or design problem from `02_what_is_wrong.md`.
> Shows current code → what it should be → what DB looks like after.

---

## Fix 1 — Store Token Expiry and Implement Real Token Refresh

**Fixes:** Bug 1 (expiry never stored) + Bug 2 (refresh returns null)

### Current (broken):
```java
// FacebookLeadgenOauth.java line 90 — COMMENTED OUT
// tokenInfo.setAT_Expiry(Long.valueOf(access_token_expiry));

// refreshTokenRequest() — does nothing
public ChannelsModel refreshTokenRequest(String acccess_token) throws Exception {
    return null;  // ← NullPointerException if ever called
}
```

### Should be:
```java
// Step 1: Store expiry in facebook_connections table
String expires_in = customJSONUtil.getString("expires_in");    // e.g. "5183944" (seconds)
if (expires_in != null) {
    long expiryMs = System.currentTimeMillis() + (Long.parseLong(expires_in) * 1000L);
    tokenInfo.setToken_expiry_ms(expiryMs);   // stored in facebook_connections.token_expiry_ms
}

// Step 2: Before each API call, check and extend token
public ChannelsModel refreshTokenRequest(String currentToken) throws Exception {
    // Facebook doesn't use refresh tokens — you EXTEND the user token
    // GET https://graph.facebook.com/v21.0/oauth/access_token
    //     ?grant_type=fb_exchange_token
    //     &client_id={CLIENT_ID}
    //     &client_secret={CLIENT_SECRET}
    //     &fb_exchange_token={currentToken}

    HashMap<String, String> params = new HashMap<>();
    params.put("grant_type", "fb_exchange_token");
    params.put("client_id",     FaceBookLeadGenConstants.CLIENT_ID);
    params.put("client_secret", FaceBookLeadGenConstants.CLIENT_SECRET);
    params.put("fb_exchange_token", currentToken);

    String response = HttpURLRequest.getHttpResponse(
        FaceBookUrlUtils.FACEBOOK_ACCESS_TOKEN_REQUEST,
        HTTPConstants.GET, params, null, null
    );

    CustomJSONUtil json = new CustomJSONUtil(response);
    ChannelsModel newToken = new ChannelsModel();
    newToken.setAccess_token(json.getString("access_token"));

    long expiryMs = System.currentTimeMillis() +
        (Long.parseLong(json.getString("expires_in")) * 1000L);
    newToken.setToken_expiry_ms(expiryMs);

    return newToken;
}
```

### DB after fix:
```
facebook_connections:
  token_expiry_ms = 1760000000000   ← now populated
  access_token    = new_extended_token
```

---

## Fix 2 — Correct the Pages List Fields Parameter

**Fixes:** Bug 3 (wrong field name `pagetoken`)

### Current (broken):
```java
// FacebookPagesListServe.java line 48
request.put("fields", "id,name,picture,pagetoken");
//                                       ↑ NOT a Facebook field
```

### Should be:
```java
request.put("fields", "id,name,picture,access_token");
//                                       ↑ correct Facebook API field name
```

### Why this matters:
- Facebook silently ignores unknown fields
- Without `access_token` in fields, the response has no page tokens
- The page token store step then saves null or empty tokens to the database

---

## Fix 3 — Fix `modified_by` Storing a Timestamp Instead of User ID

**Fixes:** Bug 4

### Current (broken):
```java
// ChannelSerivesImp.java line 190
channelsModel.setModified_by(TimeUnitUtil.now());
//                            ↑ returns 1744286400000L (epoch ms)
//                            ↑ modified_by is a user ID column
```

### Should be:
```java
channelsModel.setModified_by(userId);   // userId comes from decrypted state param
```

### DB after fix:
```
integration:
  modified_by = 1          ← actual user ID
  -- not 1744286400000 (timestamp)
```

---

## Fix 4 — Separate Ad Account Storage (New Table, Not Patching Page Row)

**Fixes:** Bug 6 + Design Problem 1 + Design Problem 2

### Current (broken):
```java
// FacebookAdAccountTokenServe.java lines 150-163
// Patches ad_account_id onto the PAGE ROW in SOCIAL table
ChannelsModel updateModel = new ChannelsModel();
updateModel.setAd_account_id(adAccountId);     // ← wrong table
updateModel.setAd_account_name(adAccountName); // ← wrong table
faceBookRepo.update(updateModel, pageChannelId);

// Only stores FIRST selected account — others dropped:
JSONObject firstAdAccount = adAccountTokens.get(0);
```

### Should be:

**New table:** `facebook_ad_accounts` (from improved schema)

```java
// FacebookAdAccountTokenServe.java — new implementation
public void storeAdAccountTokens(ArrayList<JSONObject> adAccountTokens, Long orgId,
                                  Long pageId, Integer channelType) throws Exception {

    FacebookAdAccountRepository repo = new FacebookAdAccountRepository();

    // Store ALL selected accounts, not just the first
    for (int i = 0; i < adAccountTokens.size(); i++) {
        JSONObject account = adAccountTokens.get(i);

        FacebookAdAccountModel model = new FacebookAdAccountModel();
        model.setOrg_id(orgId);
        model.setPage_id(pageId);                                  // FK to facebook_pages
        model.setAct_id(account.getString("ad_account_id"));       // "act_XXXXXX"
        model.setAccount_id(account.getString("account_id"));
        model.setAccount_name(account.getString("name"));
        model.setAccount_status(account.getInt("account_status"));
        model.setCurrency(account.optString("currency", ""));
        model.setTimezone_name(account.optString("timezone_name", ""));
        model.setIs_primary(i == 0);                               // first selected = primary
        model.setCreated_at(TimeUnitUtil.now());
        model.setUpdated_at(TimeUnitUtil.now());

        repo.saveOrUpdate(model);    // upsert on (org_id, act_id)
    }
}
```

### DB after fix:
```
facebook_ad_accounts:
  id | org_id | page_id | act_id               | account_name    | is_primary
  1  | 100    | 5       | act_765709165513273   | My Ad Account   | true
  2  | 100    | 5       | act_3618845385089076  | Second Account  | false
  -- All selected accounts stored, primary flagged
```

---

## Fix 5 — Replace SOCIAL Table Overloading with Two Dedicated Tables

**Fixes:** Design Problem 1

### Current (confusing):
```
SOCIAL table contains:
  - Row 1: account_id=FACEBOOK_USER_ID, access_token=USER_TOKEN  ← user
  - Row 2: account_id=FACEBOOK_PAGE_ID, access_token=PAGE_TOKEN  ← page
  - Row 2 also has: ad_account_id=act_XXX  ← ad account info on page row
```

### Should be:
```
facebook_connections table:
  - Row 1: fb_user_id=FACEBOOK_USER_ID, access_token=USER_TOKEN, token_expiry_ms=...

facebook_pages table:
  - Row 1: page_id=FACEBOOK_PAGE_ID, page_access_token=PAGE_TOKEN, connection_id=1

facebook_ad_accounts table:
  - Row 1: act_id=act_XXX, page_id=1, account_name=..., is_primary=true
```

### What changes in code:

| Old class | Old table | New class | New table |
|---|---|---|---|
| `SocialRepository.save(userToken)` | `SOCIAL` | `FacebookConnectionRepository.save()` | `facebook_connections` |
| `SocialRepository.save(pageToken)` | `SOCIAL` | `FacebookPageRepository.save()` | `facebook_pages` |
| patch `ad_account_id` on page row | `SOCIAL` | `FacebookAdAccountRepository.save()` | `facebook_ad_accounts` |
| `ChannelsRepository.save(token_type=1)` | `INTEGRATION` | keep but simplify — user token only | `integration` |
| `ChannelsRepository.save(token_type=2)` | `INTEGRATION` | remove — pages have their own table | — |

---

## Fix 6 — Replace Hardcoded Ad Account IDs with DB Lookup

**Fixes:** Design Problem 3

### Current (wrong):
```java
// FacebookAdsConstants.java
FACEBOOK_AD_ACCOUNT_IDS = Arrays.asList(
    "act_765709165513273",   // ← hardcoded in source code
    "act_3618845385089076",
    ...
)
```

### Should be:
```java
// FacebookAdsServe.extractFacebookAdsDataToSeparateTables()
// Load ad accounts for this org from the database
FacebookAdAccountRepository adAccountRepo = new FacebookAdAccountRepository();
List<FacebookAdAccountModel> adAccounts = adAccountRepo.getActiveByOrgId(orgId);
// SQL: SELECT * FROM facebook_ad_accounts WHERE org_id=? AND status=1

if (adAccounts.isEmpty()) {
    throw new Exception("No ad accounts configured for org_id=" + orgId +
        ". Please run /facebook/adaccounts/store first.");
}

// Use org-specific ad accounts
for (FacebookAdAccountModel account : adAccounts) {
    String actId = account.getAct_id();   // e.g. "act_765709165513273"
    // ... extract data for this account
}
```

---

## Improved Full DB Write Flow (What It Should Look Like)

```
Phase 1 — OAuth
  GET /auth/facebook → returns dialog URL (no DB write)
     ↓
  GET /callback/facebook
     ↓ (1) INSERT INTO facebook_connections
           (org_id, fb_user_id, access_token, token_expiry_ms, profile_name, profile_url)
     ↓ (2) INSERT INTO integration
           (org_id, channel_id=facebook_connections.id, channel_type=12, token_type=1)

Phase 2 — Pages
  GET /facebook/pages/list → reads facebook_connections → no DB write
     ↓
  POST /facebook/pages/store
     ↓ (3) INSERT INTO facebook_pages
           (org_id, connection_id, page_id, page_name, page_access_token, page_picture_url)
     ↓ (4) INSERT INTO job + repeated_job + job_arguments
           (FacebookLeadSyncJob, EVERY_DAY at 9AM)

Phase 3 — Ad Accounts
  GET /facebook/adaccounts/list → reads facebook_connections → no DB write
     ↓
  POST /facebook/adaccounts/store
     ↓ (5) INSERT INTO facebook_ad_accounts (one row per selected account)
           (org_id, page_id, act_id, account_name, is_primary)

Phase 4 — Extract Ads
  GET /facebook-ads/extract
     ↓ reads facebook_connections (user token) for org
     ↓ reads facebook_ad_accounts (act_ids) for org
     ↓
     FOR EACH act_id:
       (6) UPSERT INTO fb_accounts
       (7) UPSERT INTO fb_campaigns (per campaign)
       (8) UPSERT INTO fb_adsets (per adset)
       (9) UPSERT INTO fb_ads (per ad)
      (10) UPSERT INTO fb_account_insights (metrics)
      (11) UPSERT INTO fb_campaign_insights (metrics per campaign)
      (12) UPSERT INTO fb_adset_insights (metrics per adset)
     ↓
    (13) INSERT INTO job + repeated_job + job_arguments
         (FacebookRepeatedSyncJob, EVERY_TWO_HOURS)

Phase 5 — Auto Sync (every 2h)
  FacebookRepeatedSyncJob.run()
     ↓ repeat steps 6-12 for the last 2-hour window
     ↓ UPSERT (existing rows updated, new rows inserted)

Phase 6 — Lead Sync (daily 9AM)
  FacebookLeadSyncJob.run()
     ↓ reads facebook_pages for org
     ↓ reads facebook_lead_forms (last_synced_at per form)
     ↓
     FOR EACH form:
      (14) calls /v24.0/{form_id}/leads with GREATER_THAN last_synced_at
      (15) store new leads
      (16) UPDATE facebook_lead_forms SET last_synced_at = now()
```

---

## Summary: Bug Priority Order

| # | Bug | Severity | Fix Effort |
|---|-----|----------|------------|
| 1 | Token expiry never stored → breaks after 60 days | Critical | Small — uncomment + store |
| 2 | Token refresh returns null → NullPointerException | Critical | Medium — implement fb_exchange_token |
| 3 | `pagetoken` wrong field name → empty page tokens | High | Trivial — fix one string |
| 4 | reports.sql missing all tables → fresh deploy fails | Critical | High — write full schema |
| 5 | `modified_by` stores timestamp not user ID | Medium | Trivial — fix one line |
| 6 | `ad_account_id` stored on page row (wrong table) | High | Medium — new table + repo |
| 7 | Only 1 ad account per org (hardcoded `.get(0)`) | Medium | Small — loop all |
| 8 | Hardcoded 8 ad account IDs in constants | Medium | Medium — DB lookup |
| 9 | `modified_By` (capital B) in FacebookAccountModel | Low | Trivial — rename field |
| 10 | SOCIAL table overloaded with two token types | Medium | Large — refactor to new tables |
