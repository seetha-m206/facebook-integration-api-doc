# DB Flow Audit — What Is Wrong

> Real bugs and design problems found directly in the source code, with file + line references.

---

## BUG 1 — Token Expiry Is Never Stored (Silent Token Break After 60 Days)

**File:** `src/com/centilio/reports/services/FacebookLeadgenOauth.java`
**Line:** 90

```java
// THIS LINE IS COMMENTED OUT:
//  tokenInfo.setAT_Expiry(Long.valueOf(access_token_expiry));
```

**What Facebook returns:**
```json
{ "access_token": "EAA...", "token_type": "bearer", "expires_in": 5183944 }
```
`expires_in` = seconds until expiry (~60 days for Facebook user tokens).

**What happens:**
- `at_expiry` field in SOCIAL table is always `null`
- The token refresh check in `getClientAccessToken()` is:
  ```java
  if (accessTokeninfo.getAt_expiry() != null) {   // ← always false, never enters
      if (RequestUtils.isTokenExpiry(...)) {
          refreshTokenRequest(...);                 // ← never called
      }
  }
  ```
- After ~60 days, the stored access token expires silently
- All Facebook API calls start returning `401 Invalid OAuth access token`
- No error until an actual API call fails — no proactive warning

**Impact:** Production-breaking. All orgs will silently break 60 days after connection.

---

## BUG 2 — Token Refresh Not Implemented (Returns null)

**File:** `src/com/centilio/reports/services/FacebookLeadgenOauth.java`
**Lines:** 131-134

```java
@Override
public ChannelsModel refreshTokenRequest(String acccess_token) throws Exception {
    // TODO Auto-generated method stub
    return null;
}
```

**What happens:**
- Even if Bug 1 were fixed and `at_expiry` were stored, calling `refreshTokenRequest()` returns `null`
- The caller (`getClientAccessToken()`) does `crmRepository.update(accessTokeninfo, id)` on a null object → NullPointerException
- Facebook user tokens **cannot be refreshed** in the traditional OAuth2 sense. Instead, you extend them by exchanging a short-lived token for a long-lived one via:
  ```
  GET https://graph.facebook.com/v21.0/oauth/access_token
      ?grant_type=fb_exchange_token
      &client_id=...
      &client_secret=...
      &fb_exchange_token=SHORT_LIVED_TOKEN
  ```

**Impact:** If token expiry is ever fixed, the app will throw NullPointerException during refresh.

---

## BUG 3 — Wrong Facebook API Field Name for Pages List

**File:** `src/com/centilio/reports/services/FacebookPagesListServe.java`
**Line:** 48

```java
request.put("fields", "id,name,picture,pagetoken");
//                                       ↑ WRONG
```

`pagetoken` is not a valid Facebook Graph API field. The correct field name is `access_token`.

**What happens:**
- Facebook API ignores unknown fields — it returns `id`, `name`, and `picture` but **no token**
- `pageArray` in the response will have pages without tokens
- When user stores a page via `/facebook/pages/store`, the page access token will be empty string or null

**The correct call:**
```java
request.put("fields", "id,name,picture,access_token");
```

**Also in `FacebookPageTokenServe.java` line 44-48:**
```java
// This call correctly uses access_token in params but the fields list in
// PagesListServe is wrong, which means the list endpoint shows wrong data
```

**Impact:** Pages list may show pages without their access tokens. Page token storage may fail silently.

---

## BUG 4 — `modified_by` Set to a Timestamp Instead of User ID

**File:** `src/com/centilio/reports/integration/service/ChannelSerivesImp.java`
**Line:** 190

```java
channelsModel.setModified_by(TimeUnitUtil.now());
//                            ↑ returns epoch ms (Long)
//                            ↑ modified_by is supposed to be a user_id (Long)
```

**What happens:**
- The `modified_by` column in the INTEGRATION table stores a timestamp (e.g., `1744286400000`) instead of a user ID (e.g., `1`)
- Audit trails are corrupt — you can't tell which user last modified a channel record

**What it should be:**
```java
channelsModel.setModified_by(userId);  // userId comes from decrypted state
```

---

## BUG 5 — `reports.sql` Missing All Facebook Tables

**File:** `resources/reports.sql`

The entire schema file only has **one table** (the Zoho table using MySQL syntax):
```sql
CREATE TABLE IF NOT EXISTS `Zoho` ( ... );
```

**Missing tables that the code expects to exist at runtime:**
- `social` — referenced by `SocialRepository` and `IntegrationEntityConstant.Table.SOCIAL`
- `integration` — referenced by `ChannelsRepository` and `IntegrationEntityConstant.Table.INTEGRATION`
- `fb_accounts` — referenced by `FacebookAccountRepository`
- `fb_campaigns` — referenced by `FacebookCampaignRepository`
- `fb_adsets` — referenced by `FacebookAdSetRepository`
- `fb_ads` — referenced by `FacebookAdRepository`
- `fb_account_insights` — referenced by `FacebookAccountInsightsRepository`
- `fb_campaign_insights` — referenced by `FacebookCampaignInsightsRepository`
- `fb_adset_insights` — referenced by `FacebookAdSetInsightsRepository`
- `facebook_ads_report` — referenced by `FacebookAdsReportRepository`
- `repeated_job`, `job`, `job_arguments` — referenced by scheduler

**Also:** The file uses MySQL syntax (`CREATE DATABASE IF NOT EXISTS`, `USE reports`, backtick column names) but the application is configured for **PostgreSQL** (HikariCP + `org.postgresql.Driver`).

**Impact:** A fresh deployment has no tables. Everything fails immediately.

---

## BUG 6 — `ad_account_id` Stored on the Page Row (Wrong Table)

**File:** `src/com/centilio/reports/services/FacebookAdAccountTokenServe.java`
**Lines:** 150-163

```java
// UPDATE the page record with ad account info
ChannelsModel updateModel = new ChannelsModel();
updateModel.setAd_account_id(adAccountId);
updateModel.setAd_account_name(adAccountName);
faceBookRepo.update(updateModel, pageChannelId);  // SOCIAL table
```

**The problem:**
- `ad_account_id` is being written onto the **page token row** in the `SOCIAL` table
- The SOCIAL table is designed for OAuth tokens (access_token, account_id, profile info)
- Ad account metadata does not belong on a token row

**What breaks:**
- Only 1 ad account per page — hardcoded `adAccountTokens.get(0)` on line 152
- If user changes ad accounts, the update overwrites the previous one with no history
- If user has multiple pages, there's no way to link a specific ad account to a specific page correctly — both would share the same SOCIAL row structure
- `ChannelsModel` was not designed to hold `ad_account_id` — it's a patch added as extra fields (lines 24-31 of ChannelsModel.java)

---

## BUG 7 — `FacebookAdsServe` Main Method Is Commented Out

**File:** `src/com/centilio/reports/services/FacebookAdsServe.java`
**Lines:** 1-226 (all commented out with `//`)

The entire old `extractFacebookAdsData()` implementation is commented out. The action class calls:
```java
serve.extractFacebookAdsDataToSeparateTables(platform, dateRange, orgId, 1L);
```

This method must exist somewhere below line 226, but the commented-out code contains the key logic for:
- Getting the page data + ad_account_id
- Calling the API client
- Saving to separate tables

**What happens if the new method doesn't fully exist:** `NoSuchMethodError` or incomplete extraction at runtime.

---

## BUG 8 — `FacebookAccountModel` has inconsistent audit field name

**File:** `src/com/centilio/reports/model/FacebookAccountModel.java`
**Lines:** 156-165, 207-210

```java
// DECLARED AS:
private Long modified_By;   // capital B

// GETTER:
public Long getModified_By() { ... }
public void setModified_By(Long modified_By) { ... }
```

But `FacebookCampaignModel` uses:
```java
private Long modified_by;   // lowercase b
public Long getModified_by() { ... }
```

And `FacebookAccountInsightsModel` uses:
```java
private Long modified_by;   // lowercase b
```

**What happens:**
- The custom `EntityManager` uses reflection to map Java field names to SQL column names
- `modified_By` maps to column `Modified_By` (case varies by DB)
- `modified_by` maps to column `modified_by`
- On PostgreSQL (case-sensitive by default), these are different columns
- Inserts/updates on `fb_accounts` may fail or write to wrong column

---

## DESIGN PROBLEM 1 — SOCIAL Table Overloaded with Two Token Types

**Current design:**
```
SOCIAL table holds BOTH:
  - User tokens (account_id = Facebook User ID, token_type=1 tracked in INTEGRATION)
  - Page tokens (account_id = Facebook Page ID, token_type=2 tracked in INTEGRATION)
```

**Problems:**
- Looking up "is this account_id a user or a page?" requires joining with INTEGRATION
- `ad_account_id` and `ad_account_name` columns only make sense for page rows — they're dead columns on user rows
- `page_access_token` field exists in `ChannelsModel` but is never used — the page token is stored in `access_token` field instead
- Confusing to developers: same table, same columns, different semantic meaning

---

## DESIGN PROBLEM 2 — Only 1 Ad Account Supported Per Org

**File:** `src/com/centilio/reports/services/FacebookAdAccountTokenServe.java`
**Line:** 152

```java
// For now: Update the FIRST selected ad account to the page (1 ad account per page)
if (!adAccountTokens.isEmpty()) {
    JSONObject firstAdAccount = adAccountTokens.get(0);  // ← hardcoded first only
```

If user selects 3 ad accounts from the list, only the first one is stored. The others are silently dropped.

---

## DESIGN PROBLEM 3 — `FacebookAdsConstants` Has 8 Hardcoded Ad Account IDs

**File:** `src/com/centilio/reports/constants/FacebookAdsConstants.java`

```java
FACEBOOK_AD_ACCOUNT_IDS = Arrays.asList(
    "act_765709165513273",
    "act_3618845385089076",
    ...
)
```

These are specific production account IDs hardcoded in source code. This means:
- The app only syncs these specific accounts regardless of what the user selects
- Multi-tenant: every org syncs the same 8 accounts
- Changing accounts requires a code change and redeployment
- These IDs should come from the database (the ad_account_id stored per org)
