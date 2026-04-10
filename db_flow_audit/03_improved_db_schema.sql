-- ══════════════════════════════════════════════════════════════════════════════
-- IMPROVED DATABASE SCHEMA — Facebook Integration (PostgreSQL)
-- Fixes all bugs and design problems identified in the audit
-- ══════════════════════════════════════════════════════════════════════════════

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: facebook_connections
-- REPLACES: SOCIAL table (user token rows only)
-- PURPOSE: Stores one row per Facebook user account connected via OAuth
-- WHY CHANGED: SOCIAL was overloaded with both user tokens AND page tokens.
--              Splitting into facebook_connections (user) + facebook_pages (pages)
--              makes each table's purpose obvious and columns meaningful.
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS facebook_connections (
    id              BIGSERIAL PRIMARY KEY,
    org_id          BIGINT       NOT NULL,
    fb_user_id      VARCHAR(64)  NOT NULL,          -- Facebook user ID from /me
    access_token    TEXT         NOT NULL,           -- User-level access token
    token_expiry_ms BIGINT,                          -- Epoch ms when token expires (FIX for Bug 1)
    profile_name    VARCHAR(255),
    profile_url     TEXT,
    status          SMALLINT     NOT NULL DEFAULT 1, -- 1=active, 0=inactive
    created_at      BIGINT       NOT NULL,
    updated_at      BIGINT       NOT NULL,

    CONSTRAINT uq_fb_connection UNIQUE (org_id, fb_user_id)   -- one user per org
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: facebook_pages
-- REPLACES: SOCIAL table (page token rows only)
-- PURPOSE: Stores page access tokens for pages selected by the user
-- WHY CHANGED: Page tokens are semantically different from user tokens.
--              Each page has its own access token, name, and picture.
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS facebook_pages (
    id                  BIGSERIAL PRIMARY KEY,
    org_id              BIGINT       NOT NULL,
    connection_id       BIGINT       NOT NULL REFERENCES facebook_connections(id) ON DELETE CASCADE,
    page_id             VARCHAR(64)  NOT NULL,       -- Facebook Page ID
    page_name           VARCHAR(255),
    page_picture_url    TEXT,
    page_access_token   TEXT         NOT NULL,       -- Page-scoped access token
    status              SMALLINT     NOT NULL DEFAULT 1,
    created_at          BIGINT       NOT NULL,
    updated_at          BIGINT       NOT NULL,

    CONSTRAINT uq_fb_page UNIQUE (org_id, page_id)  -- one row per page per org
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: facebook_ad_accounts
-- REPLACES: ad_account_id column patched onto page row in SOCIAL
-- PURPOSE: Stores ad accounts selected by the user, linked to a page
-- WHY CHANGED: Ad accounts are not a token property — they're a separate entity.
--              Storing ad_account_id on the page row means 1 ad account per page max.
--              A dedicated table allows multiple ad accounts per org.
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS facebook_ad_accounts (
    id                BIGSERIAL PRIMARY KEY,
    org_id            BIGINT      NOT NULL,
    page_id           BIGINT      NOT NULL REFERENCES facebook_pages(id) ON DELETE CASCADE,
    act_id            VARCHAR(64) NOT NULL,          -- e.g. "act_765709165513273"
    account_id        VARCHAR(64),                   -- numeric part only
    account_name      VARCHAR(255),
    account_status    SMALLINT,                      -- 1=active, 2=disabled, etc.
    currency          VARCHAR(10),
    timezone_name     VARCHAR(64),
    is_primary        BOOLEAN     NOT NULL DEFAULT FALSE, -- which account to use for sync
    status            SMALLINT    NOT NULL DEFAULT 1,
    created_at        BIGINT      NOT NULL,
    updated_at        BIGINT      NOT NULL,

    CONSTRAINT uq_fb_ad_account UNIQUE (org_id, act_id)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: integration (keep but clarify purpose)
-- PURPOSE: Maps org_id → facebook_connections.id (the top-level connection pointer)
-- SIMPLIFIED: No longer needs token_type since user tokens and page tokens
--             are now in separate tables
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS integration (
    id              BIGSERIAL PRIMARY KEY,
    org_id          BIGINT   NOT NULL,
    user_id         BIGINT,
    channel_id      BIGINT   NOT NULL,               -- FK to facebook_connections.id
    channel_type    INT      NOT NULL,               -- 12 = FACEBOOK_LEAD_GEN
    status          SMALLINT NOT NULL DEFAULT 1,
    token_type      SMALLINT NOT NULL DEFAULT 1,     -- kept for backward compat; 1=user
    created_by      BIGINT,
    modified_by     BIGINT,                          -- FIX: should be user_id, not timestamp
    created_time    BIGINT   NOT NULL,
    modified_time   BIGINT   NOT NULL,

    CONSTRAINT uq_integration UNIQUE (org_id, channel_type, token_type)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: fb_accounts — Facebook Ad Account master data (unchanged, correct design)
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS fb_accounts (
    id              BIGSERIAL PRIMARY KEY,
    org_id          BIGINT          NOT NULL,
    account_id      VARCHAR(64)     NOT NULL,
    account_name    VARCHAR(255),
    account_status  SMALLINT,
    age             VARCHAR(32),
    amount_spent    NUMERIC(20, 4)  DEFAULT 0,
    balance         NUMERIC(20, 4)  DEFAULT 0,
    business_name   VARCHAR(255),
    currency        VARCHAR(10),
    timezone_name   VARCHAR(64),
    created_by      BIGINT,
    modified_by     BIGINT,
    created_at      BIGINT          NOT NULL,
    modified_at     BIGINT          NOT NULL,

    CONSTRAINT uq_fb_accounts UNIQUE (org_id, account_id)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: fb_campaigns
-- FIX: Added missing columns (campaign_status, campaign_effective_status)
--      that exist in the model but may be missing from the actual table
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS fb_campaigns (
    id                          BIGSERIAL PRIMARY KEY,
    org_id                      BIGINT      NOT NULL,
    account_id                  VARCHAR(64) NOT NULL,
    campaign_id                 VARCHAR(64) NOT NULL,
    campaign_name               VARCHAR(255),
    campaign_status             VARCHAR(32),
    campaign_effective_status   VARCHAR(32),
    buying_type                 VARCHAR(64),
    objective                   VARCHAR(64),
    source_campaign             VARCHAR(64),
    campaign_group_id           VARCHAR(64),
    campaign_group_name         VARCHAR(255),
    date_start                  VARCHAR(16),
    date_stop                   VARCHAR(16),
    start_time                  BIGINT,
    stop_time                   BIGINT,
    updated_time                BIGINT,
    raw_payload                 JSONB,
    created_by                  BIGINT,
    modified_by                 BIGINT,
    created_at                  BIGINT      NOT NULL,
    modified_at                 BIGINT      NOT NULL,

    CONSTRAINT uq_fb_campaigns UNIQUE (org_id, campaign_id)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: fb_adsets
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS fb_adsets (
    id                          BIGSERIAL PRIMARY KEY,
    org_id                      BIGINT      NOT NULL,
    account_id                  VARCHAR(64) NOT NULL,
    campaign_id                 VARCHAR(64) NOT NULL,
    adset_id                    VARCHAR(64) NOT NULL,
    adset_name                  VARCHAR(255),
    adset_status                VARCHAR(32),
    adset_effective_status      VARCHAR(32),
    daily_budget                NUMERIC(20, 4),
    lifetime_budget             NUMERIC(20, 4),
    bid_strategy                VARCHAR(64),
    optimization_goal           VARCHAR(64),
    billing_event               VARCHAR(64),
    targeting_summary           TEXT,
    start_time                  BIGINT,
    stop_time                   BIGINT,
    updated_time                BIGINT,
    created_by                  BIGINT,
    modified_by                 BIGINT,
    created_at                  BIGINT      NOT NULL,
    modified_at                 BIGINT      NOT NULL,

    CONSTRAINT uq_fb_adsets UNIQUE (org_id, adset_id)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: fb_ads
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS fb_ads (
    id                          BIGSERIAL PRIMARY KEY,
    org_id                      BIGINT      NOT NULL,
    account_id                  VARCHAR(64) NOT NULL,
    campaign_id                 VARCHAR(64) NOT NULL,
    adset_id                    VARCHAR(64) NOT NULL,
    ad_id                       VARCHAR(64) NOT NULL,
    ad_name                     VARCHAR(255),
    ad_status                   VARCHAR(32),
    ad_effective_status         VARCHAR(32),
    creative_id                 VARCHAR(64),
    created_by                  BIGINT,
    modified_by                 BIGINT,
    created_at                  BIGINT      NOT NULL,
    modified_at                 BIGINT      NOT NULL,

    CONSTRAINT uq_fb_ads UNIQUE (org_id, ad_id)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- MACRO: Insights table columns (shared across account/campaign/adset insights)
-- Each insights table has: core metrics + 13 action types + 13 cost_per_action types
-- ──────────────────────────────────────────────────────────────────────────────

-- TABLE: fb_account_insights
CREATE TABLE IF NOT EXISTS fb_account_insights (
    id                              BIGSERIAL PRIMARY KEY,
    org_id                          BIGINT          NOT NULL,
    account_id                      VARCHAR(64)     NOT NULL,
    date_start                      VARCHAR(16)     NOT NULL,
    date_stop                       VARCHAR(16)     NOT NULL,
    -- Core Metrics
    impressions                     BIGINT          DEFAULT 0,
    clicks                          BIGINT          DEFAULT 0,
    spend                           NUMERIC(20, 4)  DEFAULT 0,
    reach                           BIGINT          DEFAULT 0,
    frequency                       NUMERIC(10, 4)  DEFAULT 0,
    ctr                             NUMERIC(10, 6)  DEFAULT 0,
    cpc                             NUMERIC(20, 4)  DEFAULT 0,
    cpm                             NUMERIC(20, 4)  DEFAULT 0,
    -- Action Counts (13)
    action_lead                     BIGINT          DEFAULT 0,
    action_purchase                 BIGINT          DEFAULT 0,
    action_link_click               BIGINT          DEFAULT 0,
    action_add_to_cart              BIGINT          DEFAULT 0,
    action_complete_registration    BIGINT          DEFAULT 0,
    action_initiate_checkout        BIGINT          DEFAULT 0,
    action_conversion               BIGINT          DEFAULT 0,
    action_landing_page_view        BIGINT          DEFAULT 0,
    action_messaging_7d             BIGINT          DEFAULT 0,
    action_page_engagement          BIGINT          DEFAULT 0,
    action_post_engagement          BIGINT          DEFAULT 0,
    action_submit_application       BIGINT          DEFAULT 0,
    action_video_view               BIGINT          DEFAULT 0,
    -- Cost Per Actions (13)
    cost_per_lead                   NUMERIC(20, 4)  DEFAULT 0,
    cost_per_purchase               NUMERIC(20, 4)  DEFAULT 0,
    cost_per_link_click             NUMERIC(20, 4)  DEFAULT 0,
    cost_per_add_to_cart            NUMERIC(20, 4)  DEFAULT 0,
    cost_per_complete_registration  NUMERIC(20, 4)  DEFAULT 0,
    cost_per_initiate_checkout      NUMERIC(20, 4)  DEFAULT 0,
    cost_per_conversion             NUMERIC(20, 4)  DEFAULT 0,
    cost_per_landing_page_view      NUMERIC(20, 4)  DEFAULT 0,
    cost_per_messaging_7d           NUMERIC(20, 4)  DEFAULT 0,
    cost_per_page_engagement        NUMERIC(20, 4)  DEFAULT 0,
    cost_per_post_engagement        NUMERIC(20, 4)  DEFAULT 0,
    cost_per_submit_application     NUMERIC(20, 4)  DEFAULT 0,
    cost_per_video_view             NUMERIC(20, 4)  DEFAULT 0,
    -- Audit
    created_by                      BIGINT,
    modified_by                     BIGINT,
    created_at                      BIGINT          NOT NULL,
    modified_at                     BIGINT          NOT NULL,

    CONSTRAINT uq_fb_account_insights UNIQUE (org_id, account_id, date_start, date_stop)
);

-- TABLE: fb_campaign_insights (same columns + campaign_id, campaign_name)
CREATE TABLE IF NOT EXISTS fb_campaign_insights (
    id                              BIGSERIAL PRIMARY KEY,
    org_id                          BIGINT          NOT NULL,
    account_id                      VARCHAR(64)     NOT NULL,
    campaign_id                     VARCHAR(64)     NOT NULL,
    campaign_name                   VARCHAR(255),
    date_start                      VARCHAR(16)     NOT NULL,
    date_stop                       VARCHAR(16)     NOT NULL,
    impressions                     BIGINT          DEFAULT 0,
    clicks                          BIGINT          DEFAULT 0,
    spend                           NUMERIC(20, 4)  DEFAULT 0,
    reach                           BIGINT          DEFAULT 0,
    frequency                       NUMERIC(10, 4)  DEFAULT 0,
    ctr                             NUMERIC(10, 6)  DEFAULT 0,
    cpc                             NUMERIC(20, 4)  DEFAULT 0,
    cpm                             NUMERIC(20, 4)  DEFAULT 0,
    action_lead                     BIGINT          DEFAULT 0,
    action_purchase                 BIGINT          DEFAULT 0,
    action_link_click               BIGINT          DEFAULT 0,
    action_add_to_cart              BIGINT          DEFAULT 0,
    action_complete_registration    BIGINT          DEFAULT 0,
    action_initiate_checkout        BIGINT          DEFAULT 0,
    action_conversion               BIGINT          DEFAULT 0,
    action_landing_page_view        BIGINT          DEFAULT 0,
    action_messaging_7d             BIGINT          DEFAULT 0,
    action_page_engagement          BIGINT          DEFAULT 0,
    action_post_engagement          BIGINT          DEFAULT 0,
    action_submit_application       BIGINT          DEFAULT 0,
    action_video_view               BIGINT          DEFAULT 0,
    cost_per_lead                   NUMERIC(20, 4)  DEFAULT 0,
    cost_per_purchase               NUMERIC(20, 4)  DEFAULT 0,
    cost_per_link_click             NUMERIC(20, 4)  DEFAULT 0,
    cost_per_add_to_cart            NUMERIC(20, 4)  DEFAULT 0,
    cost_per_complete_registration  NUMERIC(20, 4)  DEFAULT 0,
    cost_per_initiate_checkout      NUMERIC(20, 4)  DEFAULT 0,
    cost_per_conversion             NUMERIC(20, 4)  DEFAULT 0,
    cost_per_landing_page_view      NUMERIC(20, 4)  DEFAULT 0,
    cost_per_messaging_7d           NUMERIC(20, 4)  DEFAULT 0,
    cost_per_page_engagement        NUMERIC(20, 4)  DEFAULT 0,
    cost_per_post_engagement        NUMERIC(20, 4)  DEFAULT 0,
    cost_per_submit_application     NUMERIC(20, 4)  DEFAULT 0,
    cost_per_video_view             NUMERIC(20, 4)  DEFAULT 0,
    created_by                      BIGINT,
    modified_by                     BIGINT,
    created_at                      BIGINT          NOT NULL,
    modified_at                     BIGINT          NOT NULL,

    CONSTRAINT uq_fb_campaign_insights UNIQUE (org_id, campaign_id, date_start, date_stop)
);

-- TABLE: fb_adset_insights (same columns + adset_id, adset_name)
CREATE TABLE IF NOT EXISTS fb_adset_insights (
    id                              BIGSERIAL PRIMARY KEY,
    org_id                          BIGINT          NOT NULL,
    account_id                      VARCHAR(64)     NOT NULL,
    campaign_id                     VARCHAR(64)     NOT NULL,
    adset_id                        VARCHAR(64)     NOT NULL,
    adset_name                      VARCHAR(255),
    date_start                      VARCHAR(16)     NOT NULL,
    date_stop                       VARCHAR(16)     NOT NULL,
    impressions                     BIGINT          DEFAULT 0,
    clicks                          BIGINT          DEFAULT 0,
    spend                           NUMERIC(20, 4)  DEFAULT 0,
    reach                           BIGINT          DEFAULT 0,
    frequency                       NUMERIC(10, 4)  DEFAULT 0,
    ctr                             NUMERIC(10, 6)  DEFAULT 0,
    cpc                             NUMERIC(20, 4)  DEFAULT 0,
    cpm                             NUMERIC(20, 4)  DEFAULT 0,
    action_lead                     BIGINT          DEFAULT 0,
    action_purchase                 BIGINT          DEFAULT 0,
    action_link_click               BIGINT          DEFAULT 0,
    action_add_to_cart              BIGINT          DEFAULT 0,
    action_complete_registration    BIGINT          DEFAULT 0,
    action_initiate_checkout        BIGINT          DEFAULT 0,
    action_conversion               BIGINT          DEFAULT 0,
    action_landing_page_view        BIGINT          DEFAULT 0,
    action_messaging_7d             BIGINT          DEFAULT 0,
    action_page_engagement          BIGINT          DEFAULT 0,
    action_post_engagement          BIGINT          DEFAULT 0,
    action_submit_application       BIGINT          DEFAULT 0,
    action_video_view               BIGINT          DEFAULT 0,
    cost_per_lead                   NUMERIC(20, 4)  DEFAULT 0,
    cost_per_purchase               NUMERIC(20, 4)  DEFAULT 0,
    cost_per_link_click             NUMERIC(20, 4)  DEFAULT 0,
    cost_per_add_to_cart            NUMERIC(20, 4)  DEFAULT 0,
    cost_per_complete_registration  NUMERIC(20, 4)  DEFAULT 0,
    cost_per_initiate_checkout      NUMERIC(20, 4)  DEFAULT 0,
    cost_per_conversion             NUMERIC(20, 4)  DEFAULT 0,
    cost_per_landing_page_view      NUMERIC(20, 4)  DEFAULT 0,
    cost_per_messaging_7d           NUMERIC(20, 4)  DEFAULT 0,
    cost_per_page_engagement        NUMERIC(20, 4)  DEFAULT 0,
    cost_per_post_engagement        NUMERIC(20, 4)  DEFAULT 0,
    cost_per_submit_application     NUMERIC(20, 4)  DEFAULT 0,
    cost_per_video_view             NUMERIC(20, 4)  DEFAULT 0,
    created_by                      BIGINT,
    modified_by                     BIGINT,
    created_at                      BIGINT          NOT NULL,
    modified_at                     BIGINT          NOT NULL,

    CONSTRAINT uq_fb_adset_insights UNIQUE (org_id, adset_id, date_start, date_stop)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- TABLE: facebook_lead_forms — Lead Gen form tracking
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS facebook_lead_forms (
    id              BIGSERIAL PRIMARY KEY,
    org_id          BIGINT      NOT NULL,
    page_id         BIGINT      NOT NULL REFERENCES facebook_pages(id) ON DELETE CASCADE,
    form_id         VARCHAR(64) NOT NULL,
    form_name       VARCHAR(255),
    status          VARCHAR(32),
    last_synced_at  BIGINT,             -- unix ms — used for GREATER_THAN filter in next sync
    created_at      BIGINT      NOT NULL,
    updated_at      BIGINT      NOT NULL,

    CONSTRAINT uq_fb_lead_form UNIQUE (org_id, form_id)
);

-- ──────────────────────────────────────────────────────────────────────────────
-- Scheduler tables (required by RepeatedSchedulerServe)
-- ──────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS job (
    id              BIGSERIAL PRIMARY KEY,
    job_class       VARCHAR(255) NOT NULL,
    job_type        VARCHAR(128),
    org_id          BIGINT,
    user_id         BIGINT,
    job_data        TEXT,
    status          VARCHAR(32)  NOT NULL DEFAULT 'PENDING',
    start_time      BIGINT,
    end_time        BIGINT,
    created_at      BIGINT       NOT NULL,
    updated_at      BIGINT       NOT NULL
);

CREATE TABLE IF NOT EXISTS repeated_job (
    id                          BIGSERIAL PRIMARY KEY,
    job_id                      BIGINT      REFERENCES job(id),
    repeat_type                 VARCHAR(64) NOT NULL,   -- EVERY_DAY, EVERY_TWO_HOURS, etc.
    repeat_count                INT         DEFAULT 0,
    next_run_time               BIGINT,
    end_time                    BIGINT,
    created_at                  BIGINT      NOT NULL,
    updated_at                  BIGINT      NOT NULL
);

CREATE TABLE IF NOT EXISTS job_arguments (
    id              BIGSERIAL PRIMARY KEY,
    job_id          BIGINT      REFERENCES job(id),
    org_id          BIGINT,
    user_id         BIGINT,
    job_type        VARCHAR(128),
    job_data        TEXT,
    created_at      BIGINT      NOT NULL,
    updated_at      BIGINT      NOT NULL
);

-- ──────────────────────────────────────────────────────────────────────────────
-- Indexes for performance
-- ──────────────────────────────────────────────────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_fb_connections_org     ON facebook_connections(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_pages_org           ON facebook_pages(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_ad_accounts_org     ON facebook_ad_accounts(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_accounts_org        ON fb_accounts(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_campaigns_org       ON fb_campaigns(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_campaigns_account   ON fb_campaigns(account_id);
CREATE INDEX IF NOT EXISTS idx_fb_adsets_org          ON fb_adsets(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_adsets_campaign     ON fb_adsets(campaign_id);
CREATE INDEX IF NOT EXISTS idx_fb_ads_org             ON fb_ads(org_id);
CREATE INDEX IF NOT EXISTS idx_fb_ads_adset           ON fb_ads(adset_id);
CREATE INDEX IF NOT EXISTS idx_fb_account_ins_org     ON fb_account_insights(org_id, date_start);
CREATE INDEX IF NOT EXISTS idx_fb_campaign_ins_org    ON fb_campaign_insights(org_id, date_start);
CREATE INDEX IF NOT EXISTS idx_fb_adset_ins_org       ON fb_adset_insights(org_id, date_start);
CREATE INDEX IF NOT EXISTS idx_integration_org        ON integration(org_id, channel_type);
CREATE INDEX IF NOT EXISTS idx_job_args_org_type      ON job_arguments(org_id, job_type);
