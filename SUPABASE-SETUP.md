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

Boopa now uses native browser Web Push with VAPID instead of OneSignal.
The app registers its own service worker, subscribes through the browser Push API,
and stores each device subscription in `public.push_subscriptions`.
The subscription controls are in the Alerts page; in-app Alerts continue to
work independently of device push.

### Browser-side registration

On HTTPS, Boopa registers `/service-worker.js`; the browser creates a push
subscription only after the user chooses **Enable on this device** from Alerts
and grants permission. The public VAPID key is safe to expose in `config.js`;
keep the private key only in the Supabase Edge Function environment
(server-side only).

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
sends the encrypted push. Keep only one push sender for `public.notifications`;
disable any previous OneSignal or legacy sender webhooks to avoid duplicate
phone alerts.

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

The migration `supabase/migrations/202611280100_statuses_campus_trending.sql`
adds the status and campus-post tables, hashtag arrays, reactions, reports,
RLS policies, and a private `boopa-social-media` Storage bucket. Review it and
apply it to the Supabase project before deploying the updated frontend. Do not
run it against another project: Campus Trending access is enforced against the
university stored on each signed-in student's existing `profiles` row.

The Campus Trending query uses `public.campus_trending_posts`, matching the
table and author foreign key defined by the migration. `PGRST205` means
PostgREST cannot currently resolve that relation; it does not distinguish an
unapplied migration from a stale schema cache.

First run these read-only checks in Supabase SQL Editor. The first checks
whether the expected table exists; the second lists its actual columns. Also
review the public tables query to avoid creating an equivalent duplicate:

```sql
select to_regclass('public.campus_trending_posts') as campus_trending_posts;

select column_name, data_type
from information_schema.columns
where table_schema = 'public'
  and table_name = 'campus_trending_posts'
order by ordinal_position;

select table_schema, table_name
from information_schema.tables
where table_schema = 'public'
  and table_type = 'BASE TABLE'
  and (table_name ilike '%campus%' or table_name ilike '%trending%')
order by table_name;
```

The local migrations contain no alternate Campus Trending table; the live
PostgREST endpoint currently reports `PGRST205` for the intended name.
The existing `public.posts` table is the Communities feed (`community_id`,
`body`, author, and timestamps); it has no campus/media/hashtag fields and is
not equivalent, so Campus Trending remains a separate RLS-protected table.
The migration adds author-to-profile foreign keys and indexes for campus/time,
active status expiry, hashtags, and reactions. Its authenticated RLS policies
allow status reads only while active, limit campus-post reads to the signed-in
student's university (plus the author's own posts), and restrict writes/deletes
to the authenticated owner.

1. If `to_regclass` returns `NULL` and no equivalent campus feed exists, open
   **Supabase Dashboard → SQL Editor**, review and run the full
   `supabase/migrations/202611280100_statuses_campus_trending.sql` file. It
   creates `student_statuses`, `campus_trending_posts`, related reaction/report
   tables, RLS policies, and the private media bucket. Do not run it if an
   equivalent table exists under another name; inspect/migrate that schema
   deliberately instead.
2. If the expected table already exists with the migration's columns, do not
   create another table. Run this non-destructive schema-cache reload in SQL
   Editor:

   ```sql
   NOTIFY pgrst, 'reload schema';
   ```

3. Check that `public` is listed under **Settings → API → Exposed schemas**.
   The migration grants table access only to `authenticated`; do not grant
   campus post access to `anon`. Verify using a signed-in session with:
   `/rest/v1/campus_trending_posts?select=id&limit=0`; it should return HTTP
   200. With no campus posts, the page displays its real empty state; a schema
   error is shown separately and is never presented as an empty feed.

Apply `supabase/migrations/202611280200_push_subscription_access.sql` after
the push-subscription table-creation migration.

The migration sets the bucket limit to 25 MiB and allows JPEG, PNG, WebP, MP4,
and WebM. `config.js` exposes `socialMediaMaxBytes` and
`socialVideoMaxSeconds` for lower client-side limits; the configured values
must not exceed 25 MiB and 60 seconds respectively unless the migration's
bucket and database constraints are deliberately changed as well. Media
downloads use authenticated Storage requests, so keep the bucket private.

Status expiration is enforced by the database: `expires_at` is generated from
`created_at` plus 24 hours, and RLS only exposes active statuses and their
media. Expired records and unreferenced media are retained for now; no
scheduled cleanup or deployment is included.
