# Complete Backend Flow — Facebook User Integration

> How a general Facebook user connects their account and how data flows through every backend layer.
> Every class name, method name, table name, and decision point is exact — taken directly from source code.

---

## The Big Picture (All Phases)

```
PHASE 1 ── Connect Facebook Account (OAuth)
              ↓
PHASE 2 ── Select Facebook Page
              ↓
PHASE 3 ── Select Ad Account
              ↓
PHASE 4 ── Extract Ads Data (manual trigger)
              ↓
PHASE 5 ── Auto-Sync (scheduled jobs, runs forever)
```

---

## PHASE 1 — OAuth: Connect Facebook Account

### Step 1 — Frontend calls your backend

```
GET /reports/auth/facebook?org_id=100
```

This hits:

```
Struts router (struts.xml)
  → FacebookAuthRequestAction.readAction()
```

**What `readAction()` does (line by line):**

```java
// 1. Read org_id from query param
Long orgId = getValueAsLong("org_id");

// 2. Create ChannelSerivesImp (the orchestration layer)
ChannelSerivesImp channelServe = new ChannelSerivesImp();

// 3. Ask for the auth URL
String authRequest = channelServe.getAuthRequest(ChannelTypeConstants.FACEBOOK_LEAD_GEN, orgId);
//                                                 ↑ constant value = 12

// 4. Return URL to frontend
resData.put("auth_url", authRequest);
```

---

### Step 2 — ChannelSerivesImp delegates to factory

```java
// ChannelSerivesImp.getAuthRequest()
public String getAuthRequest(int channelType, Long orgId) throws Exception {
    OAuth2 auth2 = OAuth2ServiceFactory.getOAuth2Instance(channelType, orgId);
    //             ↑ switch(12) → returns new FacebookLeadgenOauth(orgId, 1L)
    return auth2.authorizationCodeRequest();
}
```

---

### Step 3 — FacebookLeadgenOauth builds the Facebook dialog URL

```java
// FacebookLeadgenOauth.authorizationCodeRequest()

// 1. Create state JSON: {"user_id": 1, "org_id": 100}
String stateParam = createStateParam(userId, orgId);

// 2. AES-encrypt it (CSRF protection)
String encryptedState = EncryptUtil.encrypt(stateParam);

// 3. Build URL params
requestParams.put("client_id",    "YOUR_FACEBOOK_APP_ID");
requestParams.put("redirect_uri", "https://c8c5ca49165b.ngrok-free.app/reports/callback/facebook");
requestParams.put("state",        encryptedState);
requestParams.put("config_id",    "757427340533350");

// 4. Attach params to OAuth dialog base URL
// Result: https://www.facebook.com/v21.0/dialog/oauth?client_id=...&redirect_uri=...&state=...&config_id=...
return RequestUtils.urlConstructor(FaceBookUrlUtils.FACEBOOK_OAUTH_CODE_GENERATE, requestParams);
```

**Response back to frontend:**
```json
{ "auth_url": "https://www.facebook.com/v21.0/dialog/oauth?...", "success": true }
```

Frontend redirects the user to that URL. Facebook shows the permission screen.

---

### Step 4 — User approves → Facebook redirects to callback

```
GET /reports/callback/facebook?code=AUTH_CODE_HERE&state=ENCRYPTED_STATE_HERE
```

Hits: `FacebookCallBackAction.readAction()`

```java
// Extract code and state from URL
channelServe.saveAccessToken(
    ChannelTypeConstants.FACEBOOK_LEAD_GEN,  // 12
    getQueryParam("code"),                    // AUTH_CODE_HERE
    getQueryParam("state")                    // ENCRYPTED_STATE_HERE
);
```

---

### Step 5 — ChannelSerivesImp.saveAccessToken() — the main orchestrator

```java
public void saveAccessToken(int channelType, String authCode, String state) throws Exception {

    // 1. Decrypt state → recover original JSON
    String rawState = EncryptUtil.decrypt(state);
    JSONObject jsonobj = new JSONObject(rawState);

    Long orgId  = jsonobj.getLong("org_id");   // → 100
    Long userId = jsonobj.getLong("user_id");   // → 1

    // 2. Get the right OAuth2 impl
    OAuth2 auth2 = OAuth2ServiceFactory.getOAuth2Instance(channelType, orgId);
    // → new FacebookLeadgenOauth(100L, 1L)

    // 3. Exchange auth code for token
    ChannelsModel response = auth2.accessTokensRequest(authCode);

    // 4. Build IntegrationStatusModel for CHANNELS table
    IntegrationStatusModel channelsModel = new IntegrationStatusModel();
    channelsModel.setOrg_id(orgId);
    channelsModel.setUser_id(userId);
    channelsModel.setChannel_id(response.getId());   // PK from SOCIAL table
    channelsModel.setStatus(AccessTokenStatusConstants.ACTIVE);
    channelsModel.setToken_type(1);                  // 1 = user token

    // 5. Save to CHANNELS table (upsert)
    saveOrUpdateChannelsInfo(channelsModel, channelType, orgId);
}
```

---

### Step 6 — FacebookLeadgenOauth.accessTokensRequest() — the actual token exchange

```java
public ChannelsModel accessTokensRequest(String code) throws Exception {

    // ── CALL 1: Exchange code → access token ──────────────────────
    // GET https://graph.facebook.com/v21.0/oauth/access_token
    //     ?client_id=YOUR_FACEBOOK_APP_ID
    //     &client_secret=YOUR_FACEBOOK_APP_SECRET
    //     &code=AUTH_CODE_HERE
    //     &redirect_uri=https://c8c5ca49165b.ngrok-free.app/reports/callback/facebook
    requestParams.put("client_id",     FaceBookLeadGenConstants.CLIENT_ID);
    requestParams.put("client_secret", FaceBookLeadGenConstants.CLIENT_SECRET);
    requestParams.put("code",          code);
    requestParams.put("redirect_uri",  FaceBookLeadGenConstants.CALL_BACK_URL);

    String res_data = HttpURLRequest.getHttpResponse(
        FaceBookUrlUtils.FACEBOOK_ACCESS_TOKEN_REQUEST,  // https://graph.facebook.com/v21.0/oauth/access_token
        HTTPConstants.GET,
        requestParams, null, null
    );

    // Parse response
    String access_token = customJSONUtil.getString("access_token");   // long-lived user token
    String expires_in   = customJSONUtil.getString("expires_in");

    // ── CALL 2: Get user profile ──────────────────────────────────
    // GET https://graph.facebook.com/me
    //     ?access_token=USER_TOKEN
    //     &fields=picture,name
    request.put("access_token", access_token);
    request.put("fields", "picture,name");

    String res = HttpURLRequest.getHttpResponse(
        FaceBookUrlUtils.FACEBOOK_ID,   // https://graph.facebook.com/me
        HTTPConstants.GET,
        request, null, null
    );

    // Parse user info
    String account_Id   = customJSON.getString("id");           // Facebook User ID
    String url          = customJSON.getJSONObject("picture")
                              .getJSONObject("data")
                              .getString("url");                 // Profile picture
    String profileName  = customJSON.getString("name");         // Display name

    // ── Build ChannelsModel ───────────────────────────────────────
    tokenInfo.setAccess_token(access_token);
    tokenInfo.setAccount_id(account_Id);    // Facebook User ID stored here
    tokenInfo.setProfile_url(url);
    tokenInfo.setProfile_name(profileName);
    tokenInfo.setCreated_time(TimeUnitUtil.now());
    tokenInfo.setModified_time(TimeUnitUtil.now());

    // ── Save to SOCIAL table ──────────────────────────────────────
    tokenInfo = storeClientAccessToken(tokenInfo);
    // → returns tokenInfo with .id = PK from SOCIAL table

    return tokenInfo;
}
```

---

### Step 7 — storeClientAccessToken() — SOCIAL table upsert

```java
public ChannelsModel storeClientAccessToken(ChannelsModel tokenSaveInfo) throws Exception {

    String facebookUserId = tokenSaveInfo.getAccount_id();

    SocialRepository faceBookRepo = new SocialRepository();

    // Check if this Facebook user already exists
    // SQL: SELECT * FROM SOCIAL WHERE Account_Id = 'FB_USER_ID'
    ChannelsModel existing = faceBookRepo.getSocialInfo(facebookUserId);

    if (!NullSafeValidator.isValidObject(existing)) {
        // ── NEW USER: INSERT into SOCIAL ──────────────────────────
        Long newId = new SocialRepository().save(tokenSaveInfo);
        // SQL: INSERT INTO SOCIAL (access_token, account_id, profile_url, profile_name,
        //                          created_time, modified_time) VALUES (...)
        tokenSaveInfo.setId(newId);
        return tokenSaveInfo;
    }

    // ── EXISTING USER: UPDATE SOCIAL ─────────────────────────────
    tokenSaveInfo.setId(existing.getId());
    tokenSaveInfo.setAccess_token(tokenSaveInfo.getAccess_token());
    tokenSaveInfo.setModified_time(TimeUnitUtil.now());
    faceBookRepo.updateSocialInfo(tokenSaveInfo, facebookUserId);
    // SQL: UPDATE SOCIAL SET access_token=?, modified_time=? WHERE Account_Id=?

    return tokenSaveInfo;
}
```

---

### Step 8 — Back in saveAccessToken() — CHANNELS table upsert

```java
// After SOCIAL table is written, now write to CHANNELS (integration mapping)
// SQL: SELECT * FROM CHANNELS WHERE channel_type=12 AND org_id=100 AND token_type=1
IntegrationStatusModel isPresent = new ChannelsRepository().getChannelsInfo(12, 100L, 1);

if (!isPresent) {
    // INSERT into CHANNELS
    // channel_type=12, org_id=100, token_type=1 (user token),
    // channel_id=SOCIAL.id, status=ACTIVE
    channelRepo.save(integrationStatusModel);
} else {
    // UPDATE CHANNELS SET channel_id=?, modified_time=?, modified_by=? WHERE ...
    channelRepo.updateById(integrationStatusModel, ...);
}
```

**State after Phase 1:**
```
SOCIAL table:   1 row  — Facebook user token, user ID, profile name/pic
CHANNELS table: 1 row  — links org_id=100 to SOCIAL.id, token_type=1
```

---

## PHASE 2 — Select Facebook Pages

### Step 1 — Frontend calls

```
GET /reports/facebook/pages/list?org_id=100&type=12
```

Hits: `FacebookPagesListAction.readAction()`

```java
Long orgId    = getValueAsLong("org_id");   // 100
Integer type  = getValueAsInteger("type");  // 12 (FACEBOOK_LEAD_GEN)

FacebookPagesListServe pageListServe = new FacebookPagesListServe();
JSONObject pages = pageListServe.faceBookPages(type, orgId);
sendJsonResponse(pages);
```

---

### Step 2 — FacebookPagesListServe.faceBookPages()

```java
// 1. Look up CHANNELS → get channel_id for this org
//    SQL: SELECT channel_id FROM CHANNELS WHERE channel_type=12 AND org_id=100
ChannelSerivesImp channel = new ChannelSerivesImp();
long channelId = channel.getChannelsInfo(type, orgId).getChannel_id();

// 2. Load user token from SOCIAL by PK
//    SQL: SELECT * FROM SOCIAL WHERE Id = channelId
SocialRepository faceBookRepo = new SocialRepository();
ChannelsModel facebookChannel = faceBookRepo.getSocialInfoUsingPkId(channelId);

String userAccessToken  = facebookChannel.getAccess_token();   // user token
String faceBookUserId   = facebookChannel.getAccount_id();     // e.g. "10234567890"

// 3. Call Facebook Graph API
//    GET https://graph.facebook.com/{faceBookUserId}/accounts
//        ?access_token=USER_TOKEN
//        &fields=id,name,picture,pagetoken
HashMap<String, String> request = new HashMap<>();
request.put("access_token", userAccessToken);
request.put("fields", "id,name,picture,pagetoken");

String pageAccessToken = HttpURLRequest.getHttpResponse(
    "https://graph.facebook.com/" + faceBookUserId + "/accounts",
    HTTPConstants.GET, request, null, null
);

// 4. Parse response → build page list JSON
// Returns: { "pages": [ { "page_name": "...", "page_url": "..." }, ... ] }
```

---

### Step 3 — User selects a page → Frontend sends

```
POST /reports/facebook/pages/store
Body: {
  "org_id": 100,
  "type": 12,
  "pages": [
    { "pagename": "My Business Page", "pageprofile": "https://pic.url/..." }
  ]
}
```

Hits: `FacebookPageTokenAction.writeAction()`

---

### Step 4 — FacebookPageTokenServe.facbookPageTokenStore()

```java
// 1. Get USER token (token_type=1)
long channelId = channel.getChannelsInfoByTokenType(12, orgId, 1).getChannel_id();
ChannelsModel facebookChannel = faceBookRepo.getSocialInfoUsingPkId(channelId);

String userAccessToken = facebookChannel.getAccess_token();
String faceBookUserId  = facebookChannel.getAccount_id();

// 2. Re-fetch pages from Facebook (to get real page access tokens)
//    GET https://graph.facebook.com/{userId}/accounts?access_token=...
String pageAccessToken = HttpURLRequest.getHttpResponse(
    "https://graph.facebook.com/" + faceBookUserId + "/accounts",
    HTTPConstants.GET, request, null, null
);

// 3. Match user-selected pages (by name) with Facebook API response
//    → Extract: page ID, page access_token, profile_url, profile_name
for each page in Facebook response:
    if page.name matches selected page name:
        collect: pageId, access_token, profile_url, profile_name

// 4. Call facebookPageToken() to persist
```

---

### Step 5 — facebookPageToken() — stores page token

```java
// For each matched page:

// Check if page already in SOCIAL
// SQL: SELECT * FROM SOCIAL WHERE Account_Id IN (pageId1, pageId2, ...)
ArrayList<ChannelsModel> storedFBdata = faceBookRepo.getSocialInfoByPageId(PageIdList);

if (page already in SOCIAL):
    // Just update modified_time
    // SQL: UPDATE SOCIAL SET modified_time=? WHERE Id=?
    faceBookRepo.update(tokenInfo, dbpkId);
    channelRefId = dbpkId;
else:
    // INSERT new page row into SOCIAL
    // SQL: INSERT INTO SOCIAL (account_id=pageId, access_token=PAGE_TOKEN,
    //                          profile_url, profile_name, created_time, modified_time)
    Long id = faceBookRepo.save(tokenInfo);
    channelRefId = id;

// Link page to CHANNELS table (token_type=2 = page token)
channelsModel.setOrg_id(orgId);
channelsModel.setChannel_type(12);
channelsModel.setChannel_id(channelRefId);  // SOCIAL.id for the page
channelsModel.setStatus(ACTIVE);
channelsModel.setToken_type(2);             // 2 = page token

// Upsert: SQL check existing then INSERT or UPDATE in CHANNELS
channel.saveOrUpdateChannelsInfoByPKId(channelsModel, FACEBOOK, orgId);
```

**State after Phase 2:**
```
SOCIAL table:   2 rows — user row (token_type=1) + page row (token_type=2, page access token)
CHANNELS table: 2 rows — token_type=1 (user) + token_type=2 (page)
```

---

### Step 6 — Schedule daily Lead Sync Job (FacebookPageTokenAction)

```java
// Only if channel type is FACEBOOK_LEAD_GEN (12)
// Check if job already exists for this org
JobArgumentsModel jobArgumentsModel = argumentsRepository.getJobArguments(
    JobType.FACEBOOK_LEAD_SYNC_JOB, orgId
);

if (job NOT already scheduled):
    // Load org timezone from settings table
    SettingsModel settingsData = serve.getSettings(orgId);
    String timezone = settingsData.getTimezone();  // e.g. "Asia/Kolkata"

    // Calculate: Tomorrow at 9 AM in org's timezone
    ZonedDateTime tomorrow9am = LocalDate.now(zone)
        .plusDays(1)
        .atStartOfDay(zone)
        .plusHours(9);

    long jobStartMillis = tomorrow9am.toInstant().toEpochMilli();

    // Build & submit repeated job
    RepeatedJobRequest jobRequest = RepeatedJobRequest.newBuilder()
        .setJobStartTime(jobStartMillis)
        .setEndTime(RepeatedScheduleType.NEVER_EXPIRES)
        .setJobClassName("com.centilio.reports.job.FacebookLeadSyncJob")
        .setJobType(JobType.FACEBOOK_LEAD_SYNC_JOB)
        .setRepeatType(RepeatedScheduleType.EVERY_DAY)
        .setOrgId(orgId)
        .build();

    new RepeatedSchedulerServe().submit(jobRequest);

else:
    // Skip — log warning that job already exists
```

---

## PHASE 3 — Select Ad Account

### Step 1 — Frontend calls

```
GET /reports/facebook/adaccounts/list?org_id=100&type=12
```

Hits: `FacebookAdAccountsListAction.readAction()`

---

### Step 2 — FacebookAdAccountsListServe.facebookAdAccounts()

```java
// 1. Look up CHANNELS for org (no token_type filter — gets first active)
//    SQL: SELECT channel_id FROM CHANNELS WHERE channel_type=12 AND org_id=100
IntegrationStatusModel integration = channel.getChannelsInfo(type, orgId);

// Guard: if null → error "Facebook not connected, run /auth/facebook first"

long channelId = integration.getChannel_id();

// 2. Load user token from SOCIAL
//    SQL: SELECT * FROM SOCIAL WHERE Id = channelId
ChannelsModel facebookChannel = faceBookRepo.getSocialInfoUsingPkId(channelId);

String userAccessToken = facebookChannel.getAccess_token();
String faceBookUserId  = facebookChannel.getAccount_id();

// 3. Call Facebook Marketing API v19.0
//    GET https://graph.facebook.com/v19.0/{faceBookUserId}/adaccounts
//        ?access_token=USER_TOKEN
//        &fields=id,account_id,name,account_status,currency,timezone_name
request.put("access_token", userAccessToken);
request.put("fields", "id,account_id,name,account_status,currency,timezone_name");

String response = HttpURLRequest.getHttpResponse(
    "https://graph.facebook.com/v19.0/" + faceBookUserId + "/adaccounts",
    HTTPConstants.GET, request, null, null
);

// 4. Build and return: { "ad_accounts": [ { "ad_account_id", "name", "currency", ... } ] }
```

---

### Step 3 — User selects an ad account → Frontend sends

```
POST /reports/facebook/adaccounts/store
Body: {
  "org_id": 100,
  "type": 12,
  "ad_accounts": [
    { "account_name": "My Ad Account", "ad_account_id": "act_765709165513273" }
  ]
}
```

Hits: `FacebookAdAccountTokenAction.writeAction()`

---

### Step 4 — FacebookAdAccountTokenServe.facebookAdAccountTokenStore()

```java
// 1. Get USER token (token_type=1) from CHANNELS/SOCIAL
IntegrationStatusModel userIntegration = channel.getChannelsInfoByTokenType(12, orgId, 1);
// Guard: if null → error "run /auth/facebook first"

ChannelsModel facebookChannel = faceBookRepo.getSocialInfoUsingPkId(channelId);
String userAccessToken = facebookChannel.getAccess_token();
String faceBookUserId  = facebookChannel.getAccount_id();

// 2. Re-fetch ad accounts from Facebook (same API call as list step)
//    GET https://graph.facebook.com/v19.0/{userId}/adaccounts?fields=...
String response = HttpURLRequest.getHttpResponse(apiUrl, HTTPConstants.GET, request, null, null);

// 3. Build map of user-selected account names → ad_account_ids
//    e.g. { "My Ad Account" → "act_765709165513273" }
Map<String, Object> indexMap = ...;

// 4. Match selected accounts with Facebook response
for each account in Facebook response:
    if account.name in indexMap:
        collect: ad_account_id, name, status, currency, timezone

// 5. Call storeAdAccountTokens()
```

---

### Step 5 — storeAdAccountTokens() — links ad account to the page record

```java
// KEY DESIGN: The ad account is stored BY UPDATING the existing PAGE row in SOCIAL
// (1 ad account per page)

// 1. Get the PAGE record (token_type=2)
//    SQL: SELECT channel_id FROM CHANNELS WHERE channel_type=12 AND org_id=100 AND token_type=2
IntegrationStatusModel pageIntegration = channel.getChannelsInfoByTokenType(12, orgId, 2);
// Guard: if null → error "Connect a page first via /facebook/pages/store"

Long pageChannelId = pageIntegration.getChannel_id();

// 2. Load page row from SOCIAL
ChannelsModel pageRecord = faceBookRepo.getSocialInfoUsingPkId(pageChannelId);

// 3. UPDATE the page row in SOCIAL to add ad_account_id
ChannelsModel updateModel = new ChannelsModel();
updateModel.setAd_account_id("act_765709165513273");    // stored on page row
updateModel.setAd_account_name("My Ad Account");
updateModel.setModified_time(TimeUnitUtil.now());

// SQL: UPDATE SOCIAL SET ad_account_id=?, ad_account_name=?, modified_time=? WHERE Id=pageChannelId
faceBookRepo.update(updateModel, pageChannelId);
```

**State after Phase 3:**
```
SOCIAL table:   2 rows
  row 1 (user):  access_token, account_id=FB_USER_ID, token_type tracked in CHANNELS
  row 2 (page):  access_token=PAGE_TOKEN, account_id=PAGE_ID,
                 ad_account_id=act_765709165513273,   ← newly added
                 ad_account_name=My Ad Account        ← newly added

CHANNELS table: 2 rows (unchanged — token_type 1 and 2 already exist)
```

---

## PHASE 4 — Extract Ads Data (manual trigger)

### Step 1 — Frontend calls

```
GET /reports/facebook-ads/extract?platform=12&org_id=100&date_range=weekly
```

Hits: `FacebookAdsAction.readAction()`

```java
// No "action" param → falls through to default extraction
Integer platform  = getValueAsInteger("platform");   // 12
String dateRange  = getQueryParam("date_range");      // "weekly"
Long orgId        = getValueAsLong("org_id");         // 100

FacebookAdsServe serve = new FacebookAdsServe();
HashMap<String, Object> result = serve.extractFacebookAdsDataToSeparateTables(
    platform, dateRange, orgId, 1L
);
```

---

### Step 2 — FacebookAdsServe.extractFacebookAdsDataToSeparateTables()

```java
// 1. Get PAGE record (token_type=2) → page access token + ad_account_id
IntegrationStatusModel pageIntegration = new ChannelSerivesImp()
    .getChannelsInfoByTokenType(FACEBOOK_LEAD_GEN, orgId, 2);

// Load from SOCIAL
ChannelsModel pageData = faceBookRepo.getSocialInfoUsingPkId(pageIntegration.getChannel_id());

String pageAccessToken = pageData.getAccess_token();    // used as Bearer for Ads API
String actId           = pageData.getAd_account_id();  // "act_765709165513273"

// 2. Map date_range to actual dates
//    "weekly"  → date_preset=this_week
//    "monthly" → date_preset=this_month
//    "today"   → date_preset=today

// 3. Create API client
FacebookApiClientServe apiClient = new FacebookApiClientServe(pageAccessToken);
```

---

### Step 3 — FacebookApiClientServe — 4 API calls per account

**Call A — Account level insights:**
```java
// GET https://graph.facebook.com/v19.0/act_765709165513273/insights
//     ?access_token=PAGE_TOKEN
//     &level=account
//     &fields=impressions,clicks,spend,reach,frequency,ctr,cpc,cpm,
//             actions,cost_per_action_type,date_start,date_stop
//     &time_range={"since":"2026-04-04","until":"2026-04-10"}
//     &limit=500

// Retry policy: up to 3 attempts
// On HTTP 429 (rate limit): wait 2s → 4s → 8s (exponential backoff)
String response = makeApiCallWithRetry(url, params, headers);

// Parse → FacebookAdsReportModel (account-level fields)
// Returns: 1 record (aggregated account data)
```

**Call B — Campaign level insights:**
```java
// GET https://graph.facebook.com/v19.0/act_765709165513273/insights
//     ?level=campaign
//     &fields=campaign_id,campaign_name,impressions,clicks,spend,
//             reach,frequency,ctr,cpc,cpm,actions,cost_per_action_type,
//             date_start,date_stop
//     (+ same time_range, limit, access_token)

// Pagination: if response has "paging.next", fetch next page with &after=CURSOR
// Returns: List<FacebookAdsReportModel> (1 per campaign)
```

**Call C — AdSet level insights:**
```java
// GET https://graph.facebook.com/v19.0/act_765709165513273/insights
//     ?level=adset
//     &fields=campaign_id,campaign_name,adset_id,adset_name,
//             impressions,clicks,spend,reach,frequency,ctr,cpc,cpm,
//             actions,cost_per_action_type,date_start,date_stop
// Returns: List<FacebookAdsReportModel> (1 per adset)
```

**Call D — Ad level insights:**
```java
// GET https://graph.facebook.com/v19.0/act_765709165513273/insights
//     ?level=ad
//     &fields=campaign_id,campaign_name,adset_id,adset_name,ad_id,ad_name,
//             impressions,clicks,spend,reach,frequency,ctr,cpc,cpm,
//             actions,cost_per_action_type,date_start,date_stop
// Returns: List<FacebookAdsReportModel> (1 per ad)
```

---

### Step 4 — Parse & save to 7 database tables

```java
// For each API response, FacebookDataParserUtil parses the JSON including
// the "actions" array → maps to FacebookActionTypeConstants constants
// e.g. action_type="lead" → lead_count field
//      action_type="purchase" → purchase_count field

// Save to separate tables via their repositories:

FacebookAccountRepository.save(accountModel);
// SQL: INSERT INTO fb_accounts (account_id, account_name, org_id, ...) ON CONFLICT UPDATE

FacebookCampaignRepository.save(campaignModel);
// SQL: INSERT INTO fb_campaigns (campaign_id, campaign_name, account_id, org_id, ...) ON CONFLICT UPDATE

FacebookAdSetRepository.save(adSetModel);
// SQL: INSERT INTO fb_adsets (adset_id, adset_name, campaign_id, ...) ON CONFLICT UPDATE

FacebookAdRepository.save(adModel);
// SQL: INSERT INTO fb_ads (ad_id, ad_name, adset_id, ...) ON CONFLICT UPDATE

FacebookAccountInsightsRepository.save(accountInsights);
// SQL: INSERT INTO fb_account_insights (account_id, impressions, clicks, spend,
//      reach, frequency, ctr, cpc, cpm, date_start, date_stop, ...) ON CONFLICT UPDATE

FacebookCampaignInsightsRepository.save(campaignInsights);
// SQL: INSERT INTO fb_campaign_insights (...) ON CONFLICT UPDATE

FacebookAdSetInsightsRepository.save(adSetInsights);
// SQL: INSERT INTO fb_adset_insights (...) ON CONFLICT UPDATE
```

---

### Step 5 — Auto-register repeated sync job

```java
// After extraction, automatically check if repeated job exists
JobArgumentsModel existingJob = argumentsRepository.getJobArguments(
    FacebookJobConstants.JobType.FACEBOOK_ADS_SYNC_REPEATED, orgId
);

if (job does not exist OR forceRegister=true):
    // Schedule job to start in 3 minutes
    long jobStartMillis = System.currentTimeMillis() + (3 * 60 * 1000);

    RepeatedJobRequest jobRequest = RepeatedJobRequest.newBuilder()
        .setJobStartTime(jobStartMillis)
        .setEndTime(RepeatedScheduleType.NEVER_EXPIRES)
        .setJobClassName("com.centilio.reports.job.FacebookRepeatedSyncJob")
        .setJobType(FACEBOOK_ADS_SYNC_REPEATED)
        .setRepeatType(RepeatedScheduleType.EVERY_TWO_HOURS)
        .setRepeatCount(0)       // unlimited
        .setOrgId(orgId)
        .build();

    new RepeatedSchedulerServe().submit(jobRequest);
    // Writes to JOB and REPEATED_JOB tables
```

**Response returned to frontend:**
```json
{
  "status": "success",
  "data": { "total_records": 42, "accounts": 1, "campaigns": 5, "adsets": 12, "ads": 24 },
  "repeated_job_status": "registered"
}
```

---

## PHASE 5 — Ongoing Auto-Sync (Scheduled Jobs)

### Job A — FacebookRepeatedSyncJob (Ads Data, every 2 hours)

```
Scheduler fires FacebookRepeatedSyncJob.run()
     │
     ▼
1. Load job arguments:
   JobArgumentsModel jobArgs = jobArgsRepo.getJobArguments(jobId);
   Long orgId  = jobArgs.getOrgId();
   Long userId = jobArgs.getUserId();

     │
     ▼
2. Calculate time window (last 2 hours):
   long startTimeMillis = System.currentTimeMillis() - (2 * 60 * 60 * 1000);

     │
     ▼
3. Call FacebookAdsServe.extractFacebookAdsDataToSeparateTables(
       PLATFORM_FACEBOOK=12,
       dateRange=null,         ← null means use startTimeMillis instead
       orgId,
       userId,
       startTimeMillis         ← incremental sync start point
   );

     │
     ▼
4. Same 4-API-call flow as Phase 4
   → Updates all 7 tables with fresh data
   → On success: return true
   → On failure: log error, return false (scheduler reschedules)
```

### Job B — FacebookLeadSyncJob (Lead Gen, every day at 9 AM)

```
Scheduler fires FacebookLeadSyncJob (daily at org's local 9 AM)
     │
     ▼
1. Load page access token from SOCIAL (token_type=2 for org)

     │
     ▼
2. Fetch all Lead Gen forms for the page:
   GET https://graph.facebook.com/v24.0/{page_id}/leadgen_forms
       ?fields=id,name
       &limit=100
       &after={cursor if paginating}
   → Repeat until no more pages

     │
     ▼
3. For each form, fetch new leads since last sync:
   GET https://graph.facebook.com/v24.0/{form_id}/leads
       ?fields=created_time,id,ad_id,form_id
       &filtering=[{"field":"time_created","operator":"GREATER_THAN","value":{last_sync_ts}},
                   {"field":"time_created","operator":"LESS_THAN","value":{now}}]
       &limit=100
       &after={cursor if paginating}
   → Repeat until no more pages

     │
     ▼
4. Store each lead to database
   UPDATE last_sync_ts for next run
```

---

## Data Flow Summary

```
Facebook User
     │ clicks Connect Facebook
     ▼
GET /auth/facebook
     │ FacebookAuthRequestAction
     │ → ChannelSerivesImp.getAuthRequest()
     │ → OAuth2ServiceFactory.getOAuth2Instance(12)
     │ → FacebookLeadgenOauth.authorizationCodeRequest()
     │ ← auth_url (FB dialog URL)
     ▼
[User approves on Facebook]
     │
GET /callback/facebook?code=X&state=Y
     │ FacebookCallBackAction
     │ → ChannelSerivesImp.saveAccessToken()
     │     → EncryptUtil.decrypt(state) → orgId, userId
     │     → FacebookLeadgenOauth.accessTokensRequest(code)
     │         → HTTP GET /v21.0/oauth/access_token  ── FB Graph API
     │         → HTTP GET /me?fields=picture,name    ── FB Graph API
     │         → SocialRepository.save() or updateSocialInfo()
     │             → SOCIAL table  (INSERT or UPDATE)
     │     → ChannelsRepository.save() or update()
     │         → CHANNELS table (INSERT or UPDATE, token_type=1)
     ▼
GET /facebook/pages/list
     │ FacebookPagesListAction
     │ → FacebookPagesListServe.faceBookPages()
     │     → CHANNELS → SOCIAL (load user token)
     │     → HTTP GET /{userId}/accounts  ── FB Graph API
     │ ← { pages: [...] }
     ▼
POST /facebook/pages/store
     │ FacebookPageTokenAction
     │ → FacebookPageTokenServe.facbookPageTokenStore()
     │     → HTTP GET /{userId}/accounts  ── FB Graph API (re-fetch)
     │     → SocialRepository.save() or update()   → SOCIAL table (page row)
     │     → ChannelsRepository.save() or update() → CHANNELS table (token_type=2)
     │ → RepeatedSchedulerServe.submit(FACEBOOK_LEAD_SYNC_JOB)
     │     → JOB + REPEATED_JOB tables
     ▼
GET /facebook/adaccounts/list
     │ FacebookAdAccountsListAction
     │ → FacebookAdAccountsListServe.facebookAdAccounts()
     │     → CHANNELS → SOCIAL (load user token)
     │     → HTTP GET /v19.0/{userId}/adaccounts  ── FB Graph API
     │ ← { ad_accounts: [...] }
     ▼
POST /facebook/adaccounts/store
     │ FacebookAdAccountTokenAction
     │ → FacebookAdAccountTokenServe.facebookAdAccountTokenStore()
     │     → HTTP GET /v19.0/{userId}/adaccounts  ── FB Graph API (re-fetch)
     │     → SocialRepository.update(pageRecord, set ad_account_id)
     │         → SOCIAL table: page row updated with ad_account_id
     ▼
GET /facebook-ads/extract?platform=12&org_id=100&date_range=weekly
     │ FacebookAdsAction.readAction()
     │ → FacebookAdsServe.extractFacebookAdsDataToSeparateTables()
     │     → CHANNELS → SOCIAL (load page token + ad_account_id)
     │     → FacebookApiClientServe(pageAccessToken)
     │         → HTTP GET /v19.0/{actId}/insights?level=account  ── FB
     │         → HTTP GET /v19.0/{actId}/insights?level=campaign ── FB
     │         → HTTP GET /v19.0/{actId}/insights?level=adset    ── FB
     │         → HTTP GET /v19.0/{actId}/insights?level=ad       ── FB
     │         (each with retry: 3 attempts, 2s/4s/8s backoff)
     │     → FacebookAccountRepository      → fb_accounts
     │     → FacebookCampaignRepository     → fb_campaigns
     │     → FacebookAdSetRepository        → fb_adsets
     │     → FacebookAdRepository           → fb_ads
     │     → FacebookAccountInsightsRepository  → fb_account_insights
     │     → FacebookCampaignInsightsRepository → fb_campaign_insights
     │     → FacebookAdSetInsightsRepository    → fb_adset_insights
     │ → RepeatedSchedulerServe.submit(FACEBOOK_ADS_SYNC_REPEATED, EVERY_TWO_HOURS)
     │     → JOB + REPEATED_JOB tables
     ▼
[Running forever — auto-sync]
     │
     ├── Every 2 hours: FacebookRepeatedSyncJob
     │       → same 4-API-call extraction
     │       → updates all 7 tables (incremental, last 2h window)
     │
     └── Every day 9 AM: FacebookLeadSyncJob
             → /v24.0/{page_id}/leadgen_forms
             → /v24.0/{form_id}/leads (time-filtered)
             → stores new leads to DB
```
