# Boopa production setup

This project is a static React document, not a Vite or Next.js app. Frontend configuration is injected through `config.js`; `.env.local` is a local deployment reference and is intentionally ignored by Git.

Set the frontend-safe values in the generated deployment file:

```js
window.BOOPA_CONFIG = {
  supabaseUrl: "https://uhjezsadlbtrapiyzqrt.supabase.co",
  supabasePublishableKey: process.env.SUPABASE_PUBLISHABLE_KEY,
  paystackPublicKey: process.env.PAYSTACK_PUBLIC_KEY,
  paystackPlanCode: process.env.PAYSTACK_PLAN_CODE
};
```

The local variable names and deployment placeholders are documented in `.env.example`. Never place `PAYSTACK_SECRET_KEY` or `SUPABASE_SERVICE_ROLE_KEY` in `config.js`, HTML, frontend environment variables, or browser code.

Apply all migrations in `supabase/migrations`, including `202609200935_avatar_storage.sql` and `202609201132_friend_avatar_policies.sql`. These ensure the public `avatars` bucket exists, restrict avatar operations to the owner's user-id path, and limit friend-request updates to the receiving user.

### Password recovery

The login screen sends password recovery emails through Supabase Auth. In
Supabase Dashboard → Authentication → URL Configuration, set the deployed
Boopa URL as the Site URL and add the deployed origin (and any development
origins used for testing) to Redirect URLs. The recovery email returns users to
Boopa, where they can choose and confirm a new password.

## Web Push notifications

Boopa's Alerts page uses native browser Web Push with VAPID. It registers
`/service-worker.js`, subscribes through the browser Push API, and stores each
device subscription in `public.push_subscriptions`. The OneSignal Web SDK is
also initialized separately in `index.html`; it does not replace or control
Boopa's Alerts-page subscription flow.

The OneSignal worker is hosted at
`/push/onesignal/OneSignalSDKWorker.js` with scope `/push/onesignal/` so it does
not replace Boopa's root `/service-worker.js`. Configure the matching production
site origin and permission prompts in the OneSignal dashboard. SDK initialization
alone does not grant browser permission or send notifications. OneSignal
subscriptions and sends are separate from the Supabase/VAPID flow; do not
configure both providers to send the same notification event.

### Browser-side registration

On HTTPS, Boopa registers `/service-worker.js`; the browser creates a push
subscription only after the user chooses **Enable on this device** from Alerts
and grants permission. The public VAPID key is safe to expose in `config.js`;
keep the private key only in the Supabase Edge Function environment
(server-side only). Boopa waits for the worker to become active before
subscribing. Registration, subscription checks, and database operations have
bounded waits that surface an actionable error instead of leaving the setup
indicator running indefinitely; the browser permission prompt has a longer
wait because it requires a user decision.

```text
VAPID_SUBJECT=mailto:admin@boopa.app
VAPID_PUBLIC_KEY=<same public key as config.js>
VAPID_PRIVATE_KEY=<server-only private key>
PUSH_WEBHOOK_SECRET=<server-only random value>
```

Generate a key pair once if you do not already have one:

```sh
npx web-push generate-vapid-keys
```

### Database and webhook setup

The `202609201800_push_notifications.sql` migration creates the private
subscription table and RLS policies. It includes the `public.push_subscriptions`
table, a unique `(user_id, endpoint)` constraint, and user-scoped row-level
security.

Deploy `supabase/functions/push-notification` with JWT verification disabled;
the function authenticates database calls using `PUSH_WEBHOOK_SECRET`. Set
`VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, and
`PUSH_WEBHOOK_SECRET` as Supabase Edge Function secrets. Keep the same
`PUSH_WEBHOOK_SECRET` in Supabase Vault under the name
`boopa_push_webhook_secret`, then apply
`202610081300_push_delivery_webhook.sql`. This migration queues a request to the
push function after each `public.notifications` insert.

Apply `202611280200_push_subscription_access.sql` as well. It grants the
authenticated role access to its own device subscriptions while keeping RLS
ownership checks enabled. Deploy the updated function with:

```sh
supabase functions deploy push-notification --no-verify-jwt
```

The **Alerts** page contains device push controls. Enable/disable is scoped to
the current browser subscription. **Send test** calls the function with the
current user's access token; the function verifies that token and sends only to
that user's saved subscriptions. A successful response means the push provider
accepted delivery, not that every device/platform displayed it.

Push delivery requires HTTPS, a valid VAPID key pair, and browser notification
permission. On Android, use a current Chrome-based browser and enable push from
**Alerts**; PWA installation is optional. On iPhone/iPad, use iOS/iPadOS 16.4
or newer, open Boopa in Safari, use **Share → Add to Home Screen**, launch the
installed Boopa icon, then enable push from **Alerts**. iOS Web Push is
available to Home Screen web apps; ordinary Safari tabs do not receive it as
an installed web app. Background/closed-app delivery depends on platform,
network, and device settings and must be verified on each target device.

The VAPID sender fetches every active subscription for the receiving user and
sends the encrypted push. Keep only one sender connected to a given notification
event; disable any duplicate OneSignal or legacy sender webhooks to avoid
duplicate phone alerts.

Message inserts and friend-request inserts already create rows in
`public.notifications` through database triggers. The push webhook listens to
those notification rows, so it delivers message and friend-request alerts to
every active subscription for the receiving user. The message push contains
only the sender's name, not the private message content.

### Frontend deployment values

For a static deployment, inject the browser-safe VAPID public key into `config.js`:

```text
PUSH_VAPID_PUBLIC_KEY=BDxaYUK2R-LRBNIbHLW26kXVlJ92VkfBuSTFpDqTGWS3ShuLxpqv9tVChNCov_ayk8weNrneoSx0BvFd4kcUsiI
```

Keep `VAPID_PRIVATE_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, and `PUSH_WEBHOOK_SECRET`
in Supabase Edge Function secrets and never expose them in browser JavaScript or
a frontend config file.
The server-side `VAPID_PUBLIC_KEY` must match `pushVapidPublicKey` in the
deployed `config.js`; the public and private keys must be a matching key pair.

### User experience

After deployment, each user must choose **Enable on this device** once from
the Boopa **Alerts** page. Browsers require the permission prompt to be
triggered by user interaction. If permission was denied, change it in the
browser/device settings; the app will not repeatedly prompt.

The browser subscription is stored per user and device in
`public.push_subscriptions`, and invalid/expired subscriptions are removed
automatically when delivery fails.

## Paystack backend

Verification payments are handled by the Vercel Node.js API routes, not by a
Supabase Edge Function:

```text
POST /api/payments/initialize-verification
GET  /api/payments/verify-verification?reference=...
GET  /api/payments/status
POST /api/payments/cancel
POST /api/payments/paystack-webhook
```

Set these as server-only Vercel environment variables:

```text
SUPABASE_URL=https://uhjezsadlbtrapiyzqrt.supabase.co
SUPABASE_PUBLISHABLE_KEY=<existing publishable key>
SUPABASE_SERVICE_ROLE_KEY=<server-only Supabase service role key>
PAYSTACK_SECRET_KEY=<server-only Paystack secret key>
PAYSTACK_PLAN_CODE=PLN_wr6p28z1zstqalb
```

`SUPABASE_PUBLISHABLE_KEY` must be configured in the Vercel Production
environment with the same public key used by `config.js`. The production
backend reads the exact names `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`,
`SUPABASE_SERVICE_ROLE_KEY`, `PAYSTACK_SECRET_KEY`, and `PAYSTACK_PLAN_CODE`.
After changing any Vercel variable, create a new production deployment.

Configure Paystack's webhook URL as:

```text
https://boopa-con.vercel.app/api/payments/paystack-webhook
```

## Student statuses and Campus Trending

The original feature migration
`supabase/migrations/202611280100_statuses_campus_trending.sql` defines the
statuses, campus posts, reactions, reports, RLS policies, and private media
bucket. The consolidated `SUPABASE-SQL-EDITOR.sql` now includes the same
feature schema, an alternate-table preflight, and a guarded
`push_subscriptions.user_agent` addition. Review the live schema before
applying the SQL Editor script.

Campus Trending loads `public.campus_trending_posts` and then fetches the
referenced author profiles separately. This avoids making the feed depend on a
PostgREST relationship-cache entry and maps at most one profile to each post.
The intended data model still has `campus_trending_posts.author_id` referencing
`profiles.id`. A `PGRST200` relationship error from an older frontend or
another client means PostgREST does not currently resolve that relationship; it
does not distinguish a missing foreign key from a stale schema cache. Likewise,
a PostgREST missing-column error for `user_agent` does not distinguish a
missing database column from a stale schema cache.

To check the live Campus foreign key in Supabase SQL Editor:

```sql
select c.conname, pg_get_constraintdef(c.oid) as definition
from pg_constraint c
where c.conrelid = 'public.campus_trending_posts'::regclass
  and c.confrelid = 'public.profiles'::regclass
  and c.contype = 'f';
```

The expected definition is `FOREIGN KEY (author_id) REFERENCES profiles(id)`.
If it exists, reload PostgREST's cache with
`NOTIFY pgrst, 'reload schema';`. If it is absent, review the live table and
author data first, then apply
`supabase/migrations/202611280300_repair_social_schema.sql` after its documented
preflight; that migration adds the intended relationship only when the
compatible relationship is missing. Do not add a second, redundant foreign
key.

The configured project's read-only PostgREST probes currently show both
`campus_trending_posts` and `student_statuses` with the older
(`user_id`, `content`, `media_url`) shape, not the frontend's canonical
(`author_id`, `body`, `media_path`) fields; the API also does not resolve
`campus_trending_reactions` or `campus_trending_reports`. No post contents or
user IDs were fetched during these checks. Review the preflight output, then
apply the updated `SUPABASE-SQL-EDITOR.sql` if those results still match. It
preserves the legacy columns and data, maps UUID owner IDs to `author_id`,
copies `content` into `body`, adds nullable canonical media fields, creates
the missing support tables, and reloads PostgREST's schema cache. Legacy
`media_url` values remain in place and are displayed directly by the frontend.

Run these read-only checks in Supabase SQL Editor before applying the repair.
They inspect candidate table names, actual columns, foreign keys/constraints,
indexes, RLS policies, table RLS flags, and the media bucket configuration.
Review every candidate table; do not assume a similarly named table is unused.

```sql
select table_schema, table_name
from information_schema.tables
where table_type = 'BASE TABLE'
  and table_schema not in (
    'pg_catalog', 'information_schema', 'auth', 'storage',
    'extensions', 'realtime', 'vault', 'graphql', 'graphql_public'
  )
  and (
    table_name ilike '%campus%'
    or table_name ilike '%trending%'
    or table_name ilike '%status%'
    or table_name ilike '%stor%'
    or table_name = 'posts'
    or table_name = 'push_subscriptions'
  )
order by table_schema, table_name;

select column_name, data_type, is_nullable, is_generated, generation_expression
from information_schema.columns
where table_schema = 'public'
  and table_name in (
    'profiles', 'posts', 'campus_trending_posts',
    'student_statuses', 'push_subscriptions'
  )
order by table_name, ordinal_position;

select c.conrelid::regclass as table_name, c.conname, c.contype,
       pg_get_constraintdef(c.oid) as definition
from pg_constraint c
where c.conrelid in (
  select to_regclass('public.campus_trending_posts')
  union all select to_regclass('public.student_statuses')
  union all select to_regclass('public.push_subscriptions')
)
order by table_name, c.contype, c.conname;

select schemaname, tablename, indexname, indexdef
from pg_indexes
where schemaname = 'public'
  and tablename in ('campus_trending_posts', 'student_statuses', 'push_subscriptions')
order by tablename, indexname;

select schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check
from pg_policies
where (schemaname = 'public' and tablename in (
         'campus_trending_posts', 'student_statuses', 'push_subscriptions'
       ))
   or (schemaname = 'storage' and tablename = 'objects'
       and policyname ilike '%social media%')
order by schemaname, tablename, policyname;

select n.nspname as schema_name, c.relname as table_name, c.relrowsecurity
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where (n.nspname = 'public' and c.relname in (
         'campus_trending_posts', 'student_statuses', 'push_subscriptions'
       ))
   or (n.nspname = 'storage' and c.relname = 'objects');

select id, name, public, file_size_limit, allowed_mime_types
from storage.buckets
where id = 'boopa-social-media';
```

The local `public.posts` definition is the Communities feed
(`community_id`, `body`, author, and timestamps), not a Campus Trending
equivalent. The local push-subscription migration and SQL Editor script both
already declare `user_agent text`; the reported API error therefore means the
deployed database differs from that local definition or its API cache is stale.
The actual live relation, columns, indexes, policies, and bucket settings still
need to be confirmed with the read-only queries above.

If no equivalent campus/status tables exist and the expected relations are
missing, review and run the complete `SUPABASE-SQL-EDITOR.sql` file in
**Supabase Dashboard → SQL Editor**. Its social-schema section uses
`CREATE TABLE IF NOT EXISTS`, checks likely alternate names and required
profile columns, conditionally adds `user_agent`, preserves subscription
rows, sets owner/campus/expiry RLS, validates any existing media bucket
without overwriting its settings, and ends with a PostgREST reload
notification. For existing social tables it preserves old columns, fills a
missing UUID `id`, and maps known UUID owner columns (`user_id`, `student_id`,
`profile_id`, or `owner_id`) to `author_id`. Existing `expires_at` values are
preserved; generated versions are converted to ordinary columns, missing
expiries are backfilled, and a database trigger sets future expiry values to
24 hours after `created_at`. It stops if existing rows have no safe owner mapping or
a required column has an incompatible type. Do not also run the separate
repair migration for the same setup.

If the tables and `user_agent` column exist with the expected definitions and
only the schema cache is stale, do not rerun table DDL. Run:

```sql
NOTIFY pgrst, 'reload schema';
```

Confirm `public` is listed under **Settings → API → Exposed schemas**. Use an
authenticated session for
`/rest/v1/campus_trending_posts?select=id&limit=0` and
`/rest/v1/student_statuses?select=id&limit=0`; both should resolve. Do not
grant either table to `anon`. If the tables are empty, the app shows the real
empty state rather than treating a schema error as an empty feed.

For migration-based deployments, apply
`supabase/migrations/202611280200_push_subscription_access.sql` after the
push-subscription table-creation migration. The consolidated SQL Editor script
already includes the corresponding authenticated owner-only access policies.

The SQL Editor script creates a private media bucket with a 25 MiB limit and
JPEG, PNG, WebP, MP4, and WebM MIME types. It does not overwrite an existing
bucket's settings; the existing bucket must already be private, no larger than
25 MiB, and use that exact MIME-type set or the script stops for manual review.
`config.js` exposes `socialMediaMaxBytes` and
`socialVideoMaxSeconds` for lower client-side limits; the configured values
must not exceed 25 MiB and 60 seconds respectively unless the migration's
bucket and database constraints are deliberately changed as well. Media
downloads use authenticated Storage requests, so keep the bucket private.

Status expiration is enforced by the database: a trigger maintains the ordinary
`expires_at` column at 24 hours after `created_at`, and RLS only exposes active
statuses and their media. A trigger is used because PostgreSQL does not permit
the `timestamptz` interval expression as an immutable stored-generated
expression. Expired records and unreferenced media are retained for now; no
scheduled cleanup or deployment is included.
