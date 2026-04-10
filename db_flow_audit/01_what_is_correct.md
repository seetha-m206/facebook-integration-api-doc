# DB Flow Audit — What Is Correct

> These parts of your database storage flow are correctly implemented and working as designed.

---

## 1. SOCIAL + INTEGRATION Two-Table Token Design

**What you have:**
```
SOCIAL table       → stores the actual token data (access_token, account_id, profile info)
INTEGRATION table  → stores the org-to-token mapping (org_id → SOCIAL.id, token_type, status)
```

**Why it's correct:**
- Clean separation of *what the token is* from *who owns it*
- Same SOCIAL row can be referenced by multiple orgs (if they share an account)
- The `token_type` field (1=user, 2=page) cleanly separates user vs page tokens within the same structure
- `SocialRepository` handles the token data, `ChannelsRepository` handles the mapping — single responsibility per repo

---

## 2. OAuth State Param Encryption for CSRF Protection

**What you have (FacebookLeadgenOauth.java line 50):**
```java
requestParams.put(IntegrationEntityConstant.STATE, EncryptUtil.encrypt(stateParam));
```
State JSON: `{"user_id": 1, "org_id": 100}` → AES encrypted → sent to Facebook → decrypted on callback.

**Why it's correct:**
- Prevents CSRF attacks on the callback endpoint
- Ties the callback to the exact org and user who initiated the flow
- EncryptUtil.decrypt() in ChannelSerivesImp.saveAccessToken() properly recovers orgId and userId before doing anything

---

## 3. Upsert Logic in SocialRepository (storeClientAccessToken)

**What you have (FacebookLeadgenOauth.java lines 137-161):**
```java
ChannelsModel existing = faceBookRepo.getSocialInfo(facebookUserId);
if (!NullSafeValidator.isValidObject(existing)) {
    // INSERT
} else {
    // UPDATE
}
```

**Why it's correct:**
- If user reconnects Facebook, the old token row is updated rather than creating a duplicate
- `Account_Id` (Facebook User ID) is used as the natural key for lookup — correct choice since it's stable across re-auths
- Same upsert pattern is correctly applied in `ChannelsRepository` via `saveOrUpdateChannelsInfo()`

---

## 4. Guard Clauses Before Every API Call

**What you have (FacebookAdAccountsListServe.java lines 39-42):**
```java
if (integration == null || integration.getChannel_id() == null) {
    throw new Exception("Facebook user account not connected for org_id=" + orgId +
        ". Please complete OAuth flow first by visiting /auth/facebook?org_id=" + orgId);
}
```

**Why it's correct:**
- Every service validates that the required DB row exists before making any Facebook API call
- Throws a clear, actionable error message pointing to the exact endpoint to run first
- No silent null pointer exceptions — failures are explicit

---

## 5. Retry with Exponential Backoff in FacebookApiClientServe

**What you have (FacebookApiClientServe.java lines 34-66):**
```java
int maxRetries = 3;
int delay = 2000;  // 2s
for (int attempt = 1; attempt <= maxRetries; attempt++) {
    try { ... return response; }
    catch (Exception e) {
        if (contains "429" || contains "rate limit") {
            Thread.sleep(delay);
            delay *= 2;  // 2s → 4s → 8s
        } else { throw e; }
    }
}
```

**Why it's correct:**
- Facebook's Ads API has strict rate limits — this is the right pattern
- Only retries on rate-limit errors (429), not on all errors
- Exponential backoff is the correct strategy for rate limits
- After 3 failures it throws, which propagates to the action and returns an error response

---

## 6. Separate Table Per Insight Level

**What you have:**
```
fb_accounts          — account master
fb_campaigns         — campaign master
fb_adsets            — adset master
fb_ads               — ad master
fb_account_insights  — account metrics per date range
fb_campaign_insights — campaign metrics per date range
fb_adset_insights    — adset metrics per date range
```

**Why it's correct:**
- Properly normalized — master data (names, IDs) separated from performance data (impressions, spend)
- Can query any level independently without joining everything
- Insights rows can accumulate across date ranges (each is a separate row with date_start/date_stop)
- Unique constraint on `(org_id, account_id/campaign_id/adset_id)` per table prevents duplicates

---

## 7. Repo saveOrUpdate Pattern

**What you have (FacebookAccountRepository.java lines 21-38):**
```java
public long saveOrUpdate(FacebookAccountModel model) throws Exception {
    FacebookAccountModel existing = getByAccountId(model.getOrg_id(), model.getAccount_id());
    if (existing != null) {
        model.setId(existing.getId());
        EntityManager.update(model, TABLE_NAME, updateCriteria);
        return existing.getId();
    } else {
        return EntityManager.save(model, TABLE_NAME);
    }
}
```

**Why it's correct:**
- Every sync is safe to run multiple times (idempotent)
- Checks by `(org_id, account_id)` — the correct natural key
- Same pattern in all 7 repos — consistent

---

## 8. Daily Lead Sync Job Scheduling

**What you have (FacebookPageTokenAction.java lines 51-88):**
```java
// Check if job already exists before scheduling
JobArgumentsModel existingJob = argumentsRepository.getJobArguments(FACEBOOK_LEAD_SYNC_JOB, orgId);
if (!NullSafeValidator.isValidObject(jobArgumentsModel.getOrgId())) {
    // Only schedule if no existing job
    RepeatedSchedulerServe.submit(jobRequest);
}
```

**Why it's correct:**
- Idempotent — re-calling `/facebook/pages/store` won't create duplicate jobs
- Uses org's timezone for the 9 AM schedule — correct for multi-tenant multi-timezone usage
- Falls back to server timezone if org timezone is invalid (try/catch with warning log)
